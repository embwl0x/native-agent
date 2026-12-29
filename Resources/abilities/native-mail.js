/* NativeAgent ability
{
    "id": "native-mail",
    "kind": "ability",
    "version": 1,
    "face": {"page": "mail"},
    "reach": {"capabilities": ["app_write:com.apple.mail", "computer_files"], "readPaths": ["~/Library/Mail"]},
    "record": {"description": "Apple Mail through the door: list, search and read mail from Mail's local index and message files, rank senders, triage, mark read, archive, move to Trash, send, reply and save drafts through Mail's own Apple Events.", "actions": []},
    "answers": {
        "mail.recent": {"summary": "Apple Mail inbox, sent or mailbox:\"drafts\" by recipient. Body via scope + message_id + expected_message_id + expected_account_id", "description": "List Apple Mail's inbox, sent or drafts metadata and exact mailbox totals; inbox_unread_by_category counts Primary, Transactions, Updates, Promotions and unclassified across the whole inbox. Primary is not proof of a human sender. Filtered or explicitly sorted lists cover all categories. message_id:<a mail> reads its body and attachments (filename, content_type, size in bytes, 1-based index). Read-only; requires Mail → Read permission.", "class": "read", "irreversible": false, "screen": false, "returns": {"messages": ["mail"], "count": "int", "scope": "str", "detail": "bool", "summary": "str", "has_more?": "bool", "next_offset?": "str", "matching_total?": "int", "mailbox_total?": "int", "sort?": "str", "account_coverage?": "str", "accounts_not_listed?": "any", "note?": "str", "message?": "str", "scope_read_as_account?": "str", "read_ref_note?": "str", "inbox_total?": "int", "inbox_unread?": "int", "inbox_unread_by_category?": "any", "category_note?": "str"}, "args": {"type": "object", "properties": {"limit": {"type": "integer", "description": "Maximum messages to return (1-50, default 10)."}, "scope": {"type": "string", "description": "Mailbox scope: inbox (default), sent or drafts; an account's name lists that account's inbox (with mailbox, that mailbox). Keep the same scope for continuation and message-body reads."}, "mailbox": {"type": "string", "enum": ["inbox", "sent", "drafts"], "description": "Alias for scope; both must agree when supplied together."}, "all_categories": {"type": "boolean", "description": "Inbox lists show Mail's Primary and Transactions categories; true lists Updates and Promotions too."}, "unread": {"type": "boolean", "description": "true selects unread messages, false selects read messages; omit for both."}, "sort": {"type": "string", "enum": ["newest", "oldest"], "description": "Date order; default newest. Keep unchanged for continuation."}, "offset": {"description": "Copy next_offset with the same filters and sort.", "anyOf": [{"type": "string"}, {"type": "integer", "minimum": 0, "maximum": 10000}, {"type": "object", "additionalProperties": {"type": "integer", "minimum": 0, "description": ""}}]}, "body_offset": {"type": "integer", "description": "Exact detail continuation offset from body_end, up to 2000000; omit initially."}, "message_id": {"thing": "mail", "description": "A mail, or its message_id: reads it, up to 16000 characters of body.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}}, "required": [], "additionalProperties": false}},
        "mail.search": {"description": "Search Apple Mail headers in inbox, sent or drafts, all categories. Other apps or webmail via mac.apps and mac.look. Filters: query, from, since, unread, category, attachment. Newest first. Returns matching_total, has_more, next_offset and metadata, plus up to five attachment_names per message when filtering attachments. Pass inbox rows to mail.mark_read. Mail Read.", "class": "read", "irreversible": false, "screen": false, "returns": {"messages": ["mail"], "count": "int", "scope": "str", "detail": "bool", "summary": "str", "has_more?": "bool", "next_offset?": "str", "matching_total?": "int", "mailbox_total?": "int", "sort?": "str", "account_coverage?": "str", "accounts_not_listed?": "any", "note?": "str", "message?": "str", "scope_read_as_account?": "str", "read_ref_note?": "str", "inbox_total?": "int", "inbox_unread?": "int", "inbox_unread_by_category?": "any", "category_note?": "str"}, "args": {"type": "object", "properties": {"query": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "One search term or an array of terms matched with OR against mailbox subject and sender metadata. Example: [\"receipt\", \"order confirmation\"]. Keep the same terms for continuation."}, "from": {"type": "string", "description": "Sender name or address fragment, matched case and accents aside; combined with other filters using AND."}, "attachment": {"description": "true selects messages with any attachment; a nonempty string matches an attachment filename fragment, case and accents aside. Combined with other filters using AND.", "anyOf": [{"type": "boolean", "enum": [true]}, {"type": "string", "minLength": 1}]}, "since": {"type": "string", "format": "date-time", "description": "Inclusive received date: today, tomorrow, yesterday, this week or next week in the Mac's time zone, local YYYY-MM-DD, or ISO-8601 with a time zone."}, "category": {"type": "string", "description": "Mail categories: primary, transactions, updates, promotions; comma-separated categories combine. A category is not a guarantee of a human sender."}, "unread": {"type": "boolean", "description": "true selects unread messages, false selects read messages; omit for both."}, "sort": {"type": "string", "enum": ["newest", "oldest"], "description": "Date order; default newest. Keep unchanged for continuation."}, "scope": {"type": "string", "description": "Mailbox scope: inbox (default), sent or drafts; an account's name lists that account's inbox (with mailbox, that mailbox). Keep the same scope for continuation and message-body reads."}, "mailbox": {"type": "string", "enum": ["inbox", "sent", "drafts"], "description": "Alias for scope; both must agree when supplied together."}, "limit": {"type": "integer", "description": "Maximum messages to return (1-50, default 10)."}, "offset": {"description": "Copy next_offset with the same filters and sort.", "anyOf": [{"type": "string"}, {"type": "integer", "minimum": 0, "maximum": 10000}, {"type": "object", "additionalProperties": {"type": "integer", "minimum": 0, "description": ""}}]}}, "required": [], "additionalProperties": false}},
        "mail.senders": {"summary": "Read top and most frequent email senders and unread counts to identify unsubscribe candidates", "description": "Rank Apple Mail senders by exact message count in one bounded read-only grouped query, with unread count, newest date, address and display name. Covers inbox by default or all indexed mail; supports date, category and unread filters. Useful for sender frequency and unsubscribe candidates. Requires Mail Read permission and macOS Full Disk Access.", "class": "read", "irreversible": false, "screen": false, "returns": {"senders": [{"address": "str", "display_name": "str", "message_count": "int", "unread_count": "int", "newest_date?": "str"}], "count": "int", "has_more": "bool", "scope": "str", "unread_only": "bool"}, "args": {"type": "object", "properties": {"limit": {"type": "integer", "description": "Maximum senders to return (1-50, default 15)."}, "since": {"type": "string", "format": "date-time", "description": "Inclusive received date: today, tomorrow, yesterday, this week or next week in the Mac's time zone, local YYYY-MM-DD, or ISO-8601 with a time zone."}, "scope": {"type": "string", "enum": ["inbox", "all"], "description": "Mailbox scope; default inbox."}, "category": {"type": "string", "description": "Mail categories: primary, transactions, updates, promotions; comma-separated categories combine."}, "unread_only": {"type": "boolean", "description": "Count and rank only unread messages; default false."}}, "required": [], "additionalProperties": false}},
        "mail.read": {"description": "Read bodies for 1–10 selected Apple Mail messages in one bounded call. Each item is a mail from a list, or its message_id or observed workspace name, with body_offset to go on. Returns ordered per-item receipts, up to 4000 body characters each, and body_end for continuation when truncated. No rediscovery or retry; unfinished items are explicit. Requires Mail Read permission.", "class": "read", "irreversible": false, "screen": false, "returns": {"items": ["mail"], "count": "int", "completed_count": "int"}, "args": {"type": "object", "properties": {"items": {"type": "array", "minItems": 1, "maxItems": 10, "items": {"type": "object", "properties": {"name": {"type": "string", "description": "An observed workspace name, such as mail.3."}, "message_id": {"type": "integer", "description": "Or the mail itself, with its own fields."}, "body_offset": {"type": "integer", "description": "Body continuation from this item's body_end, up to 2000000; omit initially."}}, "additionalProperties": true}}}, "required": ["items"], "additionalProperties": false, "examples": [{"items": [{"name": "<observed mail name>"}]}]}},
        "mail.triage": {"description": "Triage 1–10 selected inbox messages in one bounded call: mark read, flag/unflag, then archive in the source account. Each item is a mail from a list, or its message_id or observed workspace name, with what to do. Returns ordered per-item and per-action receipts, including partial effects. Cancellation, deadline or uncertain effects stop remaining work; never replay an uncertain item. No deletion: mail.delete retains its move-to-Trash approval gate. Requires Mail Write permission.", "class": "write", "irreversible": false, "screen": false, "returns": {"items": ["any"], "count": "int", "completed_count": "int"}, "args": {"type": "object", "properties": {"items": {"type": "array", "minItems": 1, "maxItems": 10, "items": {"type": "object", "properties": {"name": {"type": "string", "description": "An observed workspace name, such as mail.3."}, "message_id": {"type": "integer", "description": "Or the mail itself, with its own fields."}, "mark_read": {"type": "boolean", "description": "true to mark this message read; omit to leave it unchanged."}, "flagged": {"type": "boolean", "description": "true to flag, false to unflag; omit to leave it unchanged."}, "archive": {"type": "boolean", "description": "true to move this message to its own account's Archive, after other requested actions."}}, "additionalProperties": true}}}, "required": ["items"], "additionalProperties": false, "examples": [{"items": [{"name": "<observed mail name>", "mark_read": true}]}]}},
        "mail.mark_read": {"description": "Mark read a selected inbox result set: pass messages from mail.search (1–50) as the only argument. Returns per-message receipts; partial or uncertain work is explicit. If unread search has_more, repeat the same search without offset after marking, since the result set shrinks. Also accepts one mail or every message with a subject. Requires Mail → Write permission.", "class": "write", "irreversible": false, "screen": false, "returns": {"action?": "str", "matched_count?": "int", "subject?": "str", "items?": ["any"], "count?": "int", "completed_count?": "int"}, "args": {"type": "object", "properties": {"messages": {"type": "array", "minItems": 1, "maxItems": 50, "items": {"thing": "mail", "description": "A mail, or its message_id.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}, "description": "Mails, or their message_ids."}, "subject": {"type": "string", "description": "Or every message with this subject."}, "sender": {"type": "string", "description": "With subject: whose."}, "message_id": {"thing": "mail", "description": "A mail, or its message_id.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}}, "required": [], "additionalProperties": false, "anyOf": [{"required": ["subject"]}, {"required": ["message_id"], "examples": [{"message_id": 1}]}, {"required": ["messages"], "examples": [{"messages": [1]}]}]}},
        "mail.archive": {"description": "Archive one inbox message or a subject only one message has. Requires Mail → Write permission.", "class": "write", "irreversible": false, "screen": false, "returns": {"action": "str", "matched_count": "int", "subject": "str"}, "args": {"type": "object", "properties": {"subject": {"type": "string", "description": "Or the subject only one message has."}, "sender": {"type": "string", "description": "With subject: whose."}, "message_id": {"thing": "mail", "description": "The mail, or its message_id.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}}, "required": [], "additionalProperties": false, "anyOf": [{"required": ["subject"]}, {"required": ["message_id"], "examples": [{"message_id": 1}]}]}},
        "mail.delete": {"description": "Move one inbox message to its account's Trash, or a subject only one inbox message has. Rechecks identity in the inbox before moving it. Never permanently deletes. A message that is not in an inbox, such as archived mail, is refused: archived mail is not reachable yet. Requires Mail → Write permission and the existing approval policy.", "class": "write", "irreversible": true, "screen": false, "returns": {"action": "str", "matched_count": "int", "subject": "str"}, "args": {"type": "object", "properties": {"subject": {"type": "string", "description": "Or the subject only one message has."}, "sender": {"type": "string", "description": "With subject: whose."}, "message_id": {"thing": "mail", "description": "The mail, or its message_id.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}}, "required": [], "additionalProperties": false, "anyOf": [{"required": ["subject"]}, {"required": ["message_id"], "examples": [{"message_id": 1}]}]}},
        "mail.send": {"description": "Send now through Apple Mail with Mail Write or Full Mac. An explicit revocation applies. Returns actual recipients and Mail acceptance. Only a matched Sent copy gives expected_message_id. Never resend for a missing id.", "class": "send", "irreversible": true, "screen": false, "returns": {"action": "str", "to?": ["str"], "cc?": ["str"], "bcc_count?": "int", "accepted": "bool", "sent_copy": "str", "subject": "str", "from?": "str", "expected_account?": "str", "expected_account_id?": "str", "expected_message_id?": "str", "id_note?": "str", "files?": ["str"], "files_note?": "str"}, "args": {"type": "object", "properties": {"to": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Recipient addresses."}, "subject": {"type": "string", "description": "Subject."}, "body": {"type": "string", "description": "Message text."}, "cc": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Copies."}, "bcc": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Blind copies."}, "files": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Attachment paths, checked as for reply.attach."}, "from": {"type": "string", "description": "Mail account address, name or id. Omit for Mail’s choice."}}, "required": ["to", "subject", "body"], "additionalProperties": false}},
        "mail.reply": {"description": "Reply in Apple Mail by inbox message or unique subject and optional sender. Mail Write. Returns recipients and acceptance. Only linked Sent gives expected_message_id. Never resend for a missing id.", "class": "send", "irreversible": true, "screen": false, "returns": {"action": "str", "to?": ["str"], "cc?": ["str"], "bcc_count?": "int", "accepted": "bool", "sent_copy": "str", "subject": "str", "from?": "str", "expected_account?": "str", "expected_account_id?": "str", "expected_message_id?": "str", "id_note?": "str", "files?": ["str"], "files_note?": "str"}, "args": {"type": "object", "properties": {"subject": {"type": "string", "description": "Unique inbox subject."}, "message_id": {"thing": "mail", "description": "The mail, or its message_id.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}, "body": {"type": "string", "description": "Message text."}, "sender": {"type": "string", "description": "Narrow a subject match by sender."}, "reply_all": {"type": "boolean", "description": "Use Reply All. Default false."}, "files": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Attachment paths, checked as for reply.attach."}, "from": {"type": "string", "description": "Mail account address, name or id. Default receiving account."}}, "required": ["body"], "additionalProperties": false, "anyOf": [{"required": ["subject"]}, {"required": ["message_id"], "examples": [{"message_id": 1}]}]}},
        "mail.draft": {"summary": "Draft new mail or a reply in Apple Mail without sending", "description": "Save in Apple Mail without sending or opening a window. Give to and subject for new mail, inbox mail or unique subject and optional sender for replies. Mail Write required. Checks subject, To, Cc, Bcc and body. If unconfirmed, check mail.recent with mailbox:\"drafts\" before repeating.", "class": "write", "irreversible": false, "screen": false, "returns": {"action": "str", "to?": ["str"], "cc?": ["str"], "bcc_count?": "int", "verification?": "str", "created?": "bool", "draft_id?": "str", "message_id?": "int", "saved_in": "str", "subject?": "str", "from?": "str", "account?": "str", "expected_account_id?": "str", "files?": ["str"], "files_seen?": "int", "files_note?": "str", "next_call?": "any", "message?": "str"}, "args": {"type": "object", "properties": {"subject": {"type": "string", "description": "Subject for a new draft or unique inbox match."}, "message_id": {"thing": "mail", "description": "The mail to answer, or its message_id; omit for a new one.", "anyOf": [{"type": "integer"}, {"type": "object", "required": ["message_id"], "properties": {"message_id": {}, "expected_message_id": {}, "expected_account": {}, "expected_account_id": {}, "position": {}, "scope": {}}}]}, "body": {"type": "string", "description": "Message text."}, "sender": {"type": "string", "description": "Narrow a subject match by sender."}, "reply_all": {"type": "boolean", "description": "Use Reply All. Default false."}, "to": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "New draft only. Omit to reply."}, "cc": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Copies. New draft only."}, "bcc": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Blind copies. New draft only."}, "files": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}], "description": "Attachment paths, checked as for reply.attach."}, "from": {"type": "string", "description": "Mail account address, name or id. Omit for Mail’s choice."}}, "required": ["body"], "additionalProperties": false, "anyOf": [{"required": ["to", "subject"]}, {"required": ["subject"], "properties": {"to": false}}, {"required": ["message_id"], "examples": [{"message_id": 1}], "properties": {"to": false}}]}}
    }
}
*/
const BUNDLE = "com.apple.mail";
const categoryData = "LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id ";
const CATEGORIES = ["primary", "transactions", "updates", "promotions"];
const NOT_CONFIGURED = "__NATIVEAGENT_MAIL_NOT_CONFIGURED__";
// One row identity travels from a listing into later reads and actions.
const IDENTITY = ["message_id", "expected_message_id", "expected_account", "expected_account_id", "position", "scope"];
// Recovery words for structured failure reasons; status, reason and effects stay the owner's.
const WORDS = {
    invalid_mail_offset: "I can’t read that place in Mail. Copy next_offset unchanged or start a fresh list.",
    missing_query: "Nothing to search for: give a word or phrase in query.",
    missing_to: "Say who it goes to in to (an email address).",
    missing_compose_subject: "Give the new message's subject in subject.",
    missing_message_selector: "Say which message: give the mail from mail.recent as message_id, or its subject.",
    missing_body: "Nothing to send or save: put the text in body.",
    invalid_message_locator: "message_id takes a mail from mail.recent, or its message_id.",
    message_not_in_inbox: "That message is no longer in the inbox; list it again with mail.recent and use the new message_id.",
    message_changed_or_moved_refresh_inbox: "That message moved or changed; list the inbox again with mail.recent and use the new message_id.",
    message_changed_or_ambiguous_refresh_inbox:
        "That message moved, changed, or its subject matches several; list the inbox again and reply by message_id.",
    no_matching_message: "No inbox message matches; list the inbox with mail.recent and pass its message_id. An archived message is no longer "
        + "in the inbox, so delete or mark it before archiving.",
    from_not_found: "No one enabled Mail account has that address, name or id, or several do; nothing was made. Give the address to send from.",
    from_not_taken: "Mail did not take that address to send from, so nothing was sent or saved.",
    mail_refused_send: "Mail declined the send. Check Outbox before sending again.",
    no_archive_mailbox: "Mail has no Archive mailbox, so nothing moved; leave it or use mail.delete.",
    mail_delete_no_match: "No inbox message matched what was given, so nothing moved to Trash; read the inbox again with mail.recent for its "
        + "current message_id. A message outside an inbox (archived mail, for example) is not reachable by this action yet.",
    mail_delete_target_changed: "The indexed message moved or changed before deletion; nothing moved to Trash. Locate it again before trying again.",
    not_an_inbox_message: "Archive, mark read, delete, reply and draft act on an inbox message, and this locator's scope names another mailbox; "
        + "nothing changed.",
    no_trash_mailbox: "Mail has no Trash mailbox for this message's account; nothing was deleted.",
    message_already_in_trash: "That message is already in Trash; it was left there and was not permanently deleted.",
    mail_lookup_timed_out: "Mail did not answer in time; nothing changed. Read it again, and if it repeats, look at Mail itself.",
    mail_index_unavailable: "Mail's message index could not be read (NativeAgent may need macOS Full Disk Access); nothing was listed or changed."
};

// MARK: envelopes

function failed(reason, message) {
    const envelope = {status: "failed", integration: "mail", reason};
    if (message !== undefined) envelope.message = message;
    // A refusal or a miss before the change; a send Mail declined may still sit in its Outbox.
    if (reason !== "mail_refused_send") envelope.effects = "none";
    return envelope;
}

function errorEnvelope(code, text, reason) {
    const envelope = {status: "failed", integration: "mail", error_code: code, error: text};
    if (reason !== undefined) envelope.reason = reason;
    return envelope;
}

function denied(remedy) {
    return {status: "denied", reason: "os_automation_denied", integration: "mail", app: "Mail", remedy: remedy === undefined ? null : remedy};
}

/// Mail's own failed answer inside an apps.call refusal, or null when the stem refused before Mail was asked.
function answered(error) {
    if (error.name !== "AppError" || error.reason === "cancelled") throw error;
    const receipt = error.receipt || {};
    const answer = receipt.result && typeof receipt.result === "object" && !Array.isArray(receipt.result) ? receipt.result : null;
    return answer && answer.bundle_id !== undefined ? answer : null;
}

/// A failed owner call becomes the verb's envelope; cancellation and non-owner faults end the run.
function appFailure(error) {
    const answer = answered(error), receipt = error.receipt || {};
    // A stem refusal (the Write switch, consent, Trust) keeps its own envelope.
    if (!answer) return receipt;
    if (["denied", "needs_consent"].includes(receipt.reason)) return denied(receipt.remedy !== undefined ? receipt.remedy : answer.remedy);
    if (receipt.effects !== undefined && receipt.effects !== "none") {
        return {status: "unknown", receipt_owner: "applescript", result_class: "unknown", effects: receipt.effects, reason: receipt.reason,
            integration: "mail", error_code: answer.code, error: answer.message};
    }
    return errorEnvelope(answer.code, answer.message, receipt.reason === "failed" ? undefined : receipt.reason);
}

/// An index or message file the stem could not read.
function fileFailure(error) {
    if (error.name !== "AppError" || error.reason === "cancelled") throw error;
    const envelope = failed("mail_index_unavailable");
    if (error.receipt && error.receipt.remedy !== undefined) envelope.remedy = error.receipt.remedy;
    return envelope;
}

class ReadFault extends Error {
    constructor(code, text, reason) { super(text); this.name = "ReadFault"; this.code = code; this.reason = reason; }
}

function faultEnvelope(error) {
    if (error.name === "ReadFault") return errorEnvelope(error.code, error.message, error.reason);
    if (error.name === "AppError" && error.reason !== "cancelled") {
        const envelope = {status: "failed", integration: "mail", reason: error.reason, error: error.message};
        if (error.receipt && error.receipt.remedy !== undefined) envelope.remedy = error.receipt.remedy;
        return envelope;
    }
    throw error;
}

/// Failed results carry the recovery words for their reason, in items and per-action receipts too.
function recovered(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return value;
    const fields = Object.assign({}, value);
    if (fields.status === "failed" && fields.integration === "mail" && typeof fields.reason === "string" && WORDS[fields.reason] !== undefined) {
        fields.message = WORDS[fields.reason];
    }
    if (Array.isArray(fields.items)) fields.items = fields.items.map(recovered);
    if (fields.actions && typeof fields.actions === "object" && !Array.isArray(fields.actions)) {
        fields.actions = Object.fromEntries(Object.entries(fields.actions).map(([key, action]) => [key, recovered(action)]));
    }
    return fields;
}

// MARK: input

const quoted = value => String(value).replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\r\n/g, "\\n").replace(/\n/g, "\\n").replace(/\r/g, "\\r");

function scalar(value) {
    if (typeof value === "string") return value;
    if (typeof value === "number") return String(value);
    if (typeof value === "boolean") return value ? "true" : "false";
    return null;
}

function strings(value) {
    if (typeof value === "string") return value ? [value] : [];
    if (Array.isArray(value)) return value.map(scalar).filter(text => text !== null && text !== "");
    return [];
}

const wholeNumber = text => /^[+-]?\d+$/.test(text) ? Number(text) : NaN;

/// A supplied numeric bound is an integer or refused; the default applies only when omitted.
function integerArgument(raw, fallback) {
    if (raw === undefined) return fallback;
    const value = typeof raw === "number" ? (Number.isInteger(raw) ? raw : NaN) : typeof raw === "string" ? wholeNumber(raw.trim()) : NaN;
    if (!Number.isSafeInteger(value)) {
        throw new ReadFault(-400, "A supplied numeric limit, offset or duration is not an integer. Correct the argument; defaults apply only when omitted.");
    }
    return value;
}

function clamped(raw, fallback, min, max) {
    return Math.max(min, Math.min(max, integerArgument(raw, fallback)));
}

/// Exact inbox locator for reads; an RFC id is required for mutations.
function locator(input, allowMissingMessageID) {
    const idText = scalar(input.message_id);
    const id = idText === null ? NaN : wholeNumber(idText.trim());
    const bare = input.expected_message_id === undefined, messageID = bare ? "" : scalar(input.expected_message_id);
    if (!Number.isSafeInteger(id) || id <= 0 || messageID === null || messageID.length >= 4096) return null;
    const bounded = value => { const text = scalar(value); return text === null || text === "" || text.length > 512 ? null : text; };
    const account = bounded(input.expected_account), accountID = bounded(input.expected_account_id);
    const positionText = scalar(input.position);
    const place = positionText === null ? NaN : wholeNumber(positionText.trim());
    const position = Number.isSafeInteger(place) && place > 0 && place < 10000000 ? place : null;
    if (messageID === "" && !bare && !(allowMissingMessageID && (account !== null || accountID !== null || position !== null))) return null;
    return {id, messageID, account, accountID, position};
}

function readScope(input) {
    const value = input.scope !== undefined ? input.scope : input.mailbox !== undefined ? input.mailbox : "inbox";
    if (typeof value !== "string" || !["inbox", "sent", "drafts"].includes(value)) return null;
    if (input.scope !== undefined && input.mailbox !== undefined && input.scope !== input.mailbox) return null;
    return value;
}

/// Archive, mark read, delete, reply and draft act on an inbox message: the locator's scope must say inbox (its default), or nothing changes.
function inboxRefusal(input) {
    const scope = readScope(input);
    if (scope === "inbox") return null;
    if (scope === null) return failed("unsupported_mailbox", "scope must be inbox, sent or drafts, as the message's row gave it; nothing changed.");
    return failed("not_an_inbox_message");
}

// MARK: Mail's own answers

function mailScript(source, readOnly, files) {
    return host.apps.call(Object.assign({bundle_id: BUNDLE, script: source, launch: true, read_only: readOnly}, files && files.length ? {files} : {})).value;
}

/// Current account and mailbox records, one {name, id, path} triple per account mailbox in scope.
/// A mailbox's path is its name under every folder that holds it ("[Gmail]/Sent Mail"), as the index's mailbox URL spells it.
function accountScript(scope) {
    const box = scope === "inbox" ? "inbox" : scope + " mailbox";
    return `
with timeout of 4 seconds
    set enabledAccounts to (accounts whose enabled is true)
    if (count of enabledAccounts) is 0 then return "${NOT_CONFIGURED}"
    set output to {}
    repeat with mb in ((mailboxes of ${box}) as list)
        set mailboxPath to (name of mb) as text
        set holder to mb
        repeat
            try
                set holder to container of holder
            on error
                exit repeat
            end try
            if class of holder is not in {container, mailbox} then exit repeat
            set mailboxPath to ((name of holder) as text) & "/" & mailboxPath
        end repeat
        set end of output to {(name of account of mb) as text, (id of account of mb) as text, mailboxPath}
    end repeat
    return output
end timeout
`;
}

function notConfigured() {
    return {status: "failed", integration: "mail", reason: "not_configured", fix: "I can’t see an enabled account in Apple Mail. Use your usual app or site, or turn on Mail in Internet Accounts."};
}

function accountRecords(value) {
    if (!Array.isArray(value)) {
        throw new ReadFault(-1, "Mail returned an invalid account/mailbox record. Repair the mailbox transport before reading it again; no coverage was "
            + "inferred.", "malformed_mail_account_header");
    }
    return value.map((record, index) => {
        if (!Array.isArray(record) || record.length !== 3 || !record.every(field => typeof field === "string")) {
            throw new ReadFault(-1, "Mail returned an invalid account/mailbox record at line " + (index + 1) + ". Repair the mailbox transport before "
                + "reading it again; no coverage was inferred.", "malformed_mail_account_header");
        }
        return {name: record[0], id: record[1], path: record[2]};
    });
}

// MARK: Mail's index

// Mail keeps one store per version directory; supported macOS releases write V10 or later and the newest present is current.
// The folder's names say which are present, so no read probes a version that is not there.
function store() {
    const missing = () => {
        const error = new Error("Mail's Envelope Index was not found under ~/Library/Mail.");
        error.name = "AppError"; error.reason = "not_found"; error.receipt = {};
        return error;
    };
    let names;
    try { names = host.files.names({path: "~/Library/Mail"}).names; } catch (error) {
        if (error.name === "AppError" && error.reason === "not_found") throw missing();
        throw error;
    }
    const versions = names.map(name => /^V(\d+)$/.exec(name)).filter(Boolean).map(match => Number(match[1])).filter(version => version >= 10);
    if (!versions.length) throw missing();
    const root = "~/Library/Mail/V" + Math.max(...versions), path = root + "/MailData/Envelope Index";
    return {root, path, uuid: indexUUID(path)};
}

function indexUUID(path) {
    const reply = host.files.query({path, sql: "SELECT CAST(value AS TEXT) FROM properties WHERE key = 'UUID'", limit: 1});
    return reply.rows[0]?.[0]?.trim() || null;
}

function query(index, sql, params, limit) {
    const request = {path: index.path, sql, params, limit};
    const reply = host.files.query(request);
    if (reply.truncated) {
        const error = new Error("Mail's index returned more rows than one bounded read holds.");
        error.name = "AppError"; error.reason = "sqlite_error"; error.receipt = {};
        throw error;
    }
    return reply.rows;
}

const text = value => value === null || value === undefined ? "" : String(value);

/// Every account type's mailbox URL is `scheme://<account id>/<mailbox path>` (imap, ews, pop, local).
function mailboxURL(value) {
    const match = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/([^/?#]*)([^?#]*)/.exec(value);
    if (!match) return null;
    try {
        return {scheme: match[1].toLowerCase(), host: decodeURIComponent(match[2]), path: decodeURIComponent(match[3])};
    } catch (error) { return null; }
}

const same = (a, b) => a.toLowerCase() === b.toLowerCase();

/// The account's mailboxes as Mail's index numbers them.
function indexMailboxes(index, accounts) {
    const ids = [...new Set(accounts.filter(account => account.id !== "").map(account => account.id.toLowerCase()))];
    if (!ids.length) return [];
    const rows = query(index, "SELECT ROWID, url FROM mailboxes WHERE " + ids.map((_, n) => "instr(lower(url), ?" + (n + 1) + ") > 0").join(" OR "),
        ids, 1000);
    return rows.map(row => ({id: row[0], url: mailboxURL(text(row[1]))})).filter(row => row.url)
        .map(row => ({id: row.id, account: row.url.host, path: row.url.path.replace(/^\//, "")}));
}

/// Mail's `Name <address>` format quotes special characters and leaves bare-address names bare.
function senderText(comment, address) {
    if (!comment || comment === address) return address;
    const bareAddress = comment.includes("@") && !/\s/.test(comment);
    const name = bareAddress || !/[()<>[\]:;@\\,."]/.test(comment) ? comment : '"' + comment.replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"';
    return address ? name + " <" + address + ">" : name;
}

const pad = (value, width) => String(value).padStart(width || 2, "0");

function localISO(seconds) {
    const date = new Date(seconds * 1000), offset = -date.getTimezoneOffset();
    const zone = offset === 0 ? "Z" : (offset > 0 ? "+" : "-") + pad(Math.floor(Math.abs(offset) / 60)) + ":" + pad(Math.abs(offset) % 60);
    return pad(date.getFullYear(), 4) + "-" + pad(date.getMonth() + 1) + "-" + pad(date.getDate()) + "T" + pad(date.getHours()) + ":"
        + pad(date.getMinutes()) + ":" + pad(date.getSeconds()) + zone;
}

const zulu = seconds => new Date(seconds * 1000).toISOString().replace(/\.\d{3}Z$/, "Z");

/// Case, accents and width aside, as the index's folded_contains matches.
const folded = value => value.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase();

/// since and category filters; bind appends a parameter and returns its placeholder.
function indexFilters(input, bind) {
    let filter = "";
    if (input.since !== undefined) {
        if (typeof input.since !== "string") return {error: failed("invalid_mail_since")};
        const value = input.since;
        let date = null;
        if (value.length === 10) {
            const parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
            if (parts) {
                const local = new Date(Number(parts[1]), Number(parts[2]) - 1, Number(parts[3]));
                const shown = pad(local.getFullYear(), 4) + "-" + pad(local.getMonth() + 1) + "-" + pad(local.getDate());
                if (shown === value) date = local;
            }
        } else if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:?\d{2})$/.test(value) && !Number.isNaN(Date.parse(value))) {
            date = new Date(Date.parse(value));
        }
        if (date === null) {
            return {error: {status: "failed", integration: "mail",
                message: "since must be a local date word, local YYYY-MM-DD, or ISO-8601 with a time zone."}};
        }
        filter += " AND m.date_received >= " + bind(Math.trunc(date.getTime() / 1000));
    }
    if (input.category !== undefined) {
        if (typeof input.category !== "string") return {error: failed("invalid_mail_category")};
        const names = input.category.split(",").map(name => name.trim());
        const indices = names.map(name => CATEGORIES.indexOf(name)).filter(index => index >= 0);
        if (!indices.length || indices.length !== names.length) return {error: failed("invalid_mail_category")};
        filter += " AND coalesce(g.model_category, 0) IN (" + indices.map(bind).join(",") + ")";
    }
    return {sql: filter};
}

function mailPlace(source, keys) {
    const data = JSON.stringify([source, keys]);
    let hash = 14695981039346656037n;
    for (let i = 0; i < data.length; i++) hash = BigInt.asUintN(64, (hash ^ BigInt(data.charCodeAt(i))) * 1099511628211n);
    return "mail:" + hash.toString(36) + ":" + JSON.stringify(keys);
}

function changedMailbox() {
    return failed("mail_source_changed", "I can’t continue from that place. The mailbox, accounts, index or filters changed. Start a fresh list.");
}

function compareLetters([time, id, account], [otherTime, otherID, otherAccount]) {
    if (time !== otherTime) return time === null ? -1 : otherTime === null ? 1 : time - otherTime;
    return id - otherID || account - otherAccount;
}

function seekLetters(after, account, oldest, params) {
    if (!after) return "";
    const [time, id] = after;
    if (id === null) return " AND 0";
    const op = oldest ? " > " : " < ";
    if (time === null) {
        params.push(account, id, after[2]);
        return " AND (" + (oldest ? "m.date_received IS NOT NULL OR " : "")
            + "(m.date_received IS NULL AND (m.ROWID, ?)" + op + "(?, ?)))";
    }
    params.push(account, time, id, after[2]);
    return " AND (" + (oldest ? "" : "m.date_received IS NULL OR ") + "(m.date_received, m.ROWID, ?)" + op + "(?, ?, ?))";
}

function mailHeader(row, id, messageID, scope) {
    return {message_id: id, expected_message_id: messageID, subject: text(row[2]) + text(row[3]),
        sender: senderText(text(row[4]), text(row[5])), date: row[6] === null ? "" : localISO(row[6]), unread: !row[7], scope};
}

function mailFilters(scope, input, terms) {
    const primaryOnly = scope === "inbox" && terms === null && ["unread", "sort", "from", "since", "category", "attachment"]
        .every(key => input[key] === undefined) && input.all_categories !== true;
    let filter = "1";
    const bindings = [];
    const bind = value => { bindings.push(value); return "?" + (bindings.length + 1); };
    if (primaryOnly) filter += " AND coalesce(g.model_category, 0) IN (0, 1)";
    if (typeof input.unread === "boolean") filter += " AND m.read = " + (input.unread ? 0 : 1);
    const patterns = (terms || []).map(term => bind(folded(term)));
    if (patterns.length) {
        filter += " AND (" + patterns.map(parameter => "(folded_contains(coalesce(m.subject_prefix, '') || coalesce(s.subject, ''), " + parameter
            + ") OR folded_contains(a.address, " + parameter + ") OR folded_contains(a.comment, " + parameter + "))").join(" OR ") + ")";
    }
    if (input.from !== undefined) {
        if (typeof input.from !== "string" || !input.from.trim()) return failed("invalid_mail_sender");
        const parameter = bind(folded(input.from));
        filter += " AND (folded_contains(a.address, " + parameter + ") OR folded_contains(a.comment, " + parameter + "))";
    }
    const dated = indexFilters(input, bind);
    if (dated.error) return dated.error;
    filter += dated.sql;
    if (input.attachment !== undefined) {
        let nameFilter = "";
        if (typeof input.attachment === "string" && input.attachment.trim()) {
            nameFilter = " AND folded_contains(x.name, " + bind(folded(input.attachment)) + ")";
        }
        else if (input.attachment !== true) return failed("invalid_mail_attachment");
        filter += " AND EXISTS (SELECT 1 FROM attachments x WHERE x.message = m.ROWID" + nameFilter + ")";
    }
    return {primaryOnly, filter, bindings, patterns};
}

function pageHeaders(page, scope, input, index) {
    const messages = page.map(({row, account}) => {
        let messageID = text(row[1]);
        if (messageID.startsWith("<") && messageID.endsWith(">")) messageID = messageID.slice(1, -1);
        const out = mailHeader(row, row[0], messageID, scope);
        if (account.name) out.expected_account = account.name;
        out.expected_account_id = account.id;
        const category = row[8] === null ? 0 : Number(row[8]);
        if (category >= 0 && category < CATEGORIES.length) out.category = CATEGORIES[category];
        return out;
    });
    if (input.attachment !== undefined && messages.length) {
        const ids = messages.map(row => row.message_id);
        const names = {};
        try {
            for (const row of query(index, "SELECT message, name FROM (SELECT message, name, row_number() OVER (PARTITION BY message ORDER BY "
                + "attachment_id, name) AS position FROM attachments WHERE message IN (" + ids.map((_, n) => "?" + (n + 1)).join(",")
                + ")) WHERE position <= 5 ORDER BY message, position", ids, 1000)) {
                (names[row[0]] = names[row[0]] || []).push(text(row[1]));
            }
        } catch (error) { return fileFailure(error); }
        messages.forEach(row => { row.attachment_names = names[row.message_id] || []; });
    }
    return messages;
}

function indexPage(accounts, input, terms, named, cursor) {
    const scope = readScope(input);
    if (!scope) return failed("unsupported_mailbox");
    const limit = clamped(input.limit, 10, 1, 50);
    if (![undefined, true, false].includes(input.unread) || ![undefined, "oldest", "newest"].includes(input.sort)) return failed("invalid_mail_filter");
    const oldest = input.sort === "oldest";
    const offsets = input.offset !== null && typeof input.offset === "object" && !Array.isArray(input.offset) ? input.offset : null;
    const listOffset = offsets || cursor ? 0 : clamped(input.offset, 0, 0, 10000);
    if (offsets && !Object.values(offsets).every(value => Number.isSafeInteger(value) && value >= 0)) return failed("invalid_mail_offset");
    if (!accounts.length) {
        if (cursor) return changedMailbox();
        return failed("mailbox_coverage_unavailable",
            "Apple Mail showed me no mailboxes here. I couldn’t check for messages.");
    }
    let index;
    try { index = store(); } catch (error) { return fileFailure(error); }
    const inbox = "m.deleted = 0 AND (m.mailbox = ?1 OR m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id = ?1))";
    const subject = "LEFT JOIN subjects s ON s.ROWID = m.subject ";
    const sender = "LEFT JOIN addresses a ON a.ROWID = m.sender ";
    const selection = mailFilters(scope, input, terms);
    if (selection.status === "failed") return selection;
    const {primaryOnly, filter, bindings, patterns} = selection;
    let mailboxes;
    try { mailboxes = indexMailboxes(index, accounts); } catch (error) { return fileFailure(error); }
    const boxes = [], notListed = [];
    const unreadByCategory = Object.fromEntries(CATEGORIES.concat(["unclassified"]).map(name => [name, 0]));
    const ordered = accounts.slice().sort((a, b) => a.id < b.id ? -1 : a.id > b.id ? 1 : a.path < b.path ? -1 : a.path > b.path ? 1 : 0);
    const sources = [];
    for (const account of ordered) {
        const unnamed = account.id === "" || account.path === "";
        const mailbox = unnamed ? undefined : mailboxes.find(box => same(box.account, account.id) && same(box.path, account.path));
        sources.push([account.id, account.path, mailbox?.id]);
        if (mailbox === undefined) {
            notListed.push(unnamed
                ? {account: account.name, reason: "account_details_unreadable",
                    message: "Mail did not give this mailbox's account id or name, so its mail is not in this list."}
                : {account: account.name, reason: "mailbox_not_in_mail_index",
                    message: "This account's requested mailbox was not found in Mail's index, so its mail is not in this list."});
        } else if (!boxes.some(box => box.mailbox.id === mailbox.id)) {
            boxes.push({account, mailbox});
        }
    }
    const source = [index.root, index.uuid, sources, scope, named, oldest, primaryOnly, terms, input.all_categories, input.unread,
        input.from, input.since, input.category, input.attachment, bindings];
    let after;
    const starts = new Map();
    if (cursor) {
        let keys;
        try { keys = JSON.parse(cursor.slice(cursor.indexOf("["))); } catch { return failed("invalid_mail_offset"); }
        if (!Array.isArray(keys) || !keys.length || !keys.every((key, i) => Array.isArray(key) && key.length === 3
            && (key[0] === null || Number.isFinite(key[0])) && ((i > 0 && key[1] === null) || (Number.isSafeInteger(key[1]) && key[1] > 0))
            && Number.isSafeInteger(key[2]) && key[2] >= 0)) return failed("invalid_mail_offset");
        if (!index.uuid || mailPlace(source, keys) !== cursor) return changedMailbox();
        after = keys[0];
        for (const key of keys.slice(1)) starts.set(key[2], key);
    }
    const candidates = [];
    const direction = oldest ? " ASC" : " DESC";
    const order = " ORDER BY m.date_received" + direction + (oldest ? " NULLS FIRST" : " NULLS LAST") + ", m.ROWID" + direction;
    const compare = (a, b) => oldest ? compareLetters(a, b) : compareLetters(b, a);
    const matches = " FROM messages m " + (patterns.length ? subject : "") + (patterns.length || input.from !== undefined ? sender : "")
        + (primaryOnly || input.category !== undefined ? categoryData : "") + "WHERE " + inbox + " AND " + filter;
    for (const [at, box] of boxes.entries()) {
        const {account, mailbox} = box;
        const params = [mailbox.id, ...bindings];
        let total = 0, unread = 0, count = 0;
        try {
            for (const row of query(index, "SELECT coalesce(g.model_category, 0), count(*), coalesce(sum(m.read = 0), 0) FROM messages m "
                + categoryData + "WHERE " + inbox + " GROUP BY coalesce(g.model_category, 0)",
                [mailbox.id], 1000)) {
                const category = Number(row[0]), categoryUnread = Number(row[2]);
                total += Number(row[1]); unread += categoryUnread;
                if (primaryOnly && (category === 0 || category === 1)) count += Number(row[1]);
                unreadByCategory[category >= 0 && category < CATEGORIES.length ? CATEGORIES[category] : "unclassified"] += categoryUnread;
            }
            const skip = offsets && Number.isSafeInteger(offsets[account.id]) ? offsets[account.id] : listOffset;
            const size = limit + 1 + (skip ? 1 : 0);
            const seek = seekLetters(starts.get(at) || after, at, oldest, params);
            const filtered = !primaryOnly && filter !== "1";
            const number = filtered ? "count(*) AS n FROM hits" : (primaryOnly ? count : total) + " AS n";
            const sql = "WITH hits AS " + (filtered ? "MATERIALIZED " : "") + "(SELECT m.ROWID AS rowid, m.date_received" + matches
                + "), page AS (SELECT m.rowid AS id FROM hits m WHERE 1" + seek + order + " LIMIT ?" + (skip ? " OFFSET ?" : "")
                + ") SELECT m.ROWID, g.message_id_header, m.subject_prefix, s.subject, a.comment, a.address, m.date_received, m.read, "
                + "g.model_category, hits_count.n FROM (SELECT " + number + ") hits_count LEFT JOIN page ON 1 "
                + "LEFT JOIN messages m ON m.ROWID = page.id " + subject + sender + categoryData + order;
            params.push(size);
            if (skip) params.push(skip - 1);
            const rows = query(index, sql, params, size);
            Object.assign(box, {total, unread, count: Number(rows[0][9])});
            if (rows[0][0] === null) rows.length = 0;
            const key = row => [row[6], row[0], at];
            if (rows.some(row => !Number.isSafeInteger(row[0]) || row[0] <= 0 || (row[6] !== null && !Number.isFinite(row[6])))) {
                return failed("mail_index_unavailable");
            }
            if (skip) starts.set(at, rows.length ? key(rows[0]) : [null, null, at]);
            for (const row of skip ? rows.slice(1) : rows) candidates.push({key: key(row), row, account});
        } catch (error) { return fileFailure(error); }
    }
    candidates.sort((a, b) => compare(a.key, b.key));
    const page = candidates.slice(0, limit);
    const messages = pageHeaders(page, scope, input, index);
    if (!Array.isArray(messages)) return messages;
    try { if (indexUUID(index.path) !== index.uuid) return changedMailbox(); } catch (error) { return fileFailure(error); }
    const result = {status: !boxes.length ? "failed" : !notListed.length ? "completed" : "partial",
        account_coverage: notListed.length ? "partial" : "complete", count: messages.length, messages, scope, detail: false,
        summary: messages.length + (messages.length === 1 ? " message" : " messages") + ", headers only",
        sort: oldest ? "oldest" : "newest",
        mailbox_total: boxes.reduce((sum, box) => sum + box.total, 0)};
    result.has_more = candidates.length > limit;
    result.matching_total = boxes.reduce((sum, box) => sum + box.count, 0);
    if (patterns.length) {
        result.note = "Apple Mail sender and subject only.";
    } else if (primaryOnly) {
        result.note = "Apple Mail Primary and Transactions. all_categories:true includes Updates and Promotions.";
    }
    if (result.has_more && index.uuid) {
        const last = page[page.length - 1].key;
        const pending = [...starts.values()].filter(key => key[1] === null || compare(key, last) > 0);
        result.next_offset = mailPlace(source, [last, ...pending]);
    }
    if (scope === "inbox") {
        result.inbox_total = result.mailbox_total;
        result.inbox_unread = boxes.reduce((sum, box) => sum + box.unread, 0);
        result.inbox_unread_by_category = unreadByCategory;
        result.category_note = "Unread totals ignore filters. Primary can include automated mail. Unknown codes are unclassified.";
    }
    if (notListed.length) {
        if (!boxes.length) result.reason = "mailbox_coverage_unavailable";
        for (const key of ["mailbox_total", "inbox_total", "inbox_unread", "matching_total", "inbox_unread_by_category", "category_note"]) {
            delete result[key];
        }
        result.accounts_not_listed = notListed;
        result.message = "I couldn’t check " + notListed.map(row => row.account || "an account").join(", ") + "."
            + (boxes.length ? " I checked the other accounts." : "");
    }
    if (result.has_more && !index.uuid) {
        result.status = "partial";
        result.reason = "mail_index_id_missing";
        result.message = (result.message ? result.message + " " : "") + "I can’t continue because Mail’s index has no ID.";
    }
    return result;
}

function workspaceRead(given, terms) {
    const input = Object.assign({}, given);
    const named = typeof input.scope === "string" && input.scope.trim()
        && !["inbox", "sent", "drafts"].includes(input.scope) ? input.scope.trim() : null;
    if (named !== null) input.scope = input.mailbox !== undefined ? input.mailbox : "inbox";
    const scope = readScope(input);
    if (!scope) {
        return {status: "failed", integration: "mail", reason: "unsupported_mailbox",
            message: "Accepted scopes: inbox, sent, drafts. scope and mailbox must agree when both are supplied."};
    }
    if (input.message_id !== undefined && !locator(input, true)) {
        return {status: "failed", integration: "mail", reason: "invalid_message_locator",
            message: "Give message_id a mail from mail.recent, or its message_id."};
    }
    try {
        if (input.message_id !== undefined) {
            const offset = bodyOffset(integerArgument(input.body_offset, 0));
            if (offset === null) throw new ReadFault(-400, "Give body_offset as an integer from 0 to " + lastBodyOffset + ".");
            const read = fileRead(input, false, offset);
            return {status: "completed", count: 1, messages: [read], scope, detail: true,
                summary: read.body ? "1 message with body" : "1 message, no body text"};
        }
        let records;
        try { records = mailScript(accountScript(scope), true); } catch (error) { return readFailure(error); }
        const cursor = typeof input.offset === "string" && input.offset.startsWith("mail:") ? input.offset : null;
        if (records === NOT_CONFIGURED) return cursor ? changedMailbox() : notConfigured();
        const accounts = accountRecords(records);
        if (named === null) return indexPage(accounts, input, terms, named, cursor);
        const matched = accounts.filter(account => same(account.name, named) || same(account.id, named));
        if (!matched.length) {
            if (cursor) return changedMailbox();
            const names = [...new Set(accounts.map(account => account.name).filter(Boolean))];
            return {status: "failed", integration: "mail", reason: "unsupported_mailbox", accepted_scopes: ["inbox", "sent", "drafts"], accounts: names,
                message: "\"" + named + "\" is neither a mailbox scope nor one of Mail's accounts. Pass scope inbox, sent or drafts, or one account's "
                    + "name (" + names.join(", ") + ") for that account's inbox. Nothing was read."};
        }
        const page = indexPage(matched, input, terms, named, cursor);
        page.scope_read_as_account = matched[0].name;
        return page;
    } catch (error) { return faultEnvelope(error); }
}

/// A read changes nothing, so the outcome-unknown caution for sends does not apply. One attempt per request: an immediate rerun would wait on the same
/// dialog or busy Mail.
function readFailure(error) {
    const envelope = appFailure(error);
    if (["app_timeout", "blocked_by_dialog"].includes(error.reason) && envelope.integration === "mail") {
        return {status: "failed", integration: "mail", error_code: envelope.error_code, reason: error.reason,
            error: "Mail did not answer this read in time (it may be showing a dialog or busy syncing). Nothing was changed. When Mail is ready, call "
                + "mail.recent again; for a message body, use the scope and identifiers from a fresh row.", detail: envelope.error};
    }
    return envelope;
}

function recent(input) { return workspaceRead(input, null); }

function search(input) {
    const terms = strings(input.query).map(term => term.trim());
    if ((input.query !== undefined && !terms.length) || !terms.every(term => term !== "")) return failed("missing_query");
    return workspaceRead(input, terms);
}

function senders(input) {
    const scope = input.scope !== undefined ? input.scope : "inbox";
    if ((scope !== "inbox" && scope !== "all") || ![undefined, true, false].includes(input.unread_only)) return failed("invalid_mail_filter");
    let accounts = [];
    try {
        if (scope === "inbox") {
            let records;
            try { records = mailScript(accountScript("inbox"), true); } catch (error) { return appFailure(error); }
            if (records === NOT_CONFIGURED) return notConfigured();
            accounts = accountRecords(records);
            if (!accounts.length) {
                return failed("inbox_coverage_unavailable",
                    "Apple Mail showed me no inboxes. I couldn’t check senders.");
            }
        }
        let index;
        try { index = store(); } catch (error) { return fileFailure(error); }
        const bindings = [];
        const bind = value => { bindings.push(value); return "?" + bindings.length; };
        const dated = indexFilters(input, bind);
        if (dated.error) return dated.error;
        let filter = "m.deleted = 0" + dated.sql;
        if (input.unread_only === true) filter += " AND m.read = 0";
        if (scope === "inbox") {
            let mailboxes;
            try { mailboxes = indexMailboxes(index, accounts); } catch (error) { return fileFailure(error); }
            const matched = new Set(), ids = [];
            for (const box of mailboxes) {
                const at = accounts.findIndex(account => account.id !== "" && account.path !== "" && same(box.account, account.id)
                    && same(box.path, account.path));
                if (at >= 0) { matched.add(at); ids.push(box.id); }
            }
            if (matched.size !== accounts.length) return failed("inbox_coverage_unavailable");
            const selected = ids.map(bind).join(",");
            filter += " AND (m.mailbox IN (" + selected + ") OR m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id IN (" + selected + ")))";
        }
        const limit = clamped(input.limit, 15, 1, 50);
        let rows;
        try {
            rows = query(index, "SELECT lower(trim(coalesce(a.address, ''))), a.comment, count(*), sum(m.read = 0), max(m.date_received) "
                + "FROM messages m LEFT JOIN addresses a ON a.ROWID = m.sender " + (input.category !== undefined ? categoryData : "")
                + "WHERE " + filter + " GROUP BY lower(trim(coalesce(a.address, ''))) "
                + "ORDER BY count(*) DESC, max(m.date_received) DESC, lower(trim(coalesce(a.address, ''))) LIMIT " + (limit + 1), bindings, limit + 1);
        } catch (error) {
            return fileFailure(error);
        }
        const list = rows.slice(0, limit).map(row => ({address: text(row[0]), display_name: text(row[1]), message_count: Number(row[2]), unread_count: Number(row[3] || 0),
            newest_date: row[4] === null ? null : zulu(Math.trunc(row[4]))}));
        return {status: "completed", scope, count: list.length, has_more: rows.length > limit, unread_only: input.unread_only === true, senders: list};
    } catch (error) { return faultEnvelope(error); }
}

const lastBodyOffset = 2000000;
function bodyOffset(value = 0) {
    return Number.isInteger(value) && value >= 0 && value <= lastBodyOffset ? value : null;
}

const graphemes = new Intl.Segmenter(undefined, {granularity: "grapheme"});
const identity = value => value.replace(/^[\s<>]+|[\s<>]+$/g, "");

/// The index locates the file; the index and the RFC header must both match the paired identity.
function fileRead(input, batch, offset, readStore = store) {
    const exact = locator(input, true);
    if (!exact || exact.accountID === null && input.expected_account_id !== undefined && input.expected_account_id !== null) {
        throw new ReadFault(6, "This is not a mail from mail.recent; list it again and give that row, or its message_id.");
    }
    const mismatch = () => new ReadFault(7, "Mismatch: message_id " + exact.id + " is a different email than expected_message_id names. Use the "
        + "identifiers from one fresh mail.recent row.");
    const unavailable = () => new ReadFault(1, "Mail's index is unavailable. Check Mail's index and Full Disk Access.");
    let index, rows;
    try {
        index = readStore();
        rows = query(index, "SELECT b.url, g.message_id_header, m.subject_prefix, s.subject, a.comment, a.address, m.date_received, m.read "
            + "FROM messages m JOIN mailboxes b ON b.ROWID = m.mailbox LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id "
            + "LEFT JOIN subjects s ON s.ROWID = m.subject LEFT JOIN addresses a ON a.ROWID = m.sender WHERE m.ROWID = ?1 AND m.deleted = 0",
            [exact.id], 1);
    } catch (error) {
        if (error.name !== "AppError" || error.reason === "cancelled") throw error;
        throw unavailable();
    }
    if (!rows.length) {
        throw new ReadFault(8, "Mail's index has no message " + exact.id + "; it was deleted or moved. Call mail.recent again and use one fresh row.");
    }
    const row = rows[0], mailbox = mailboxURL(text(row[0]));
    if (!mailbox || !index.uuid) throw unavailable();
    if (exact.accountID === null) exact.accountID = mailbox.host;
    else if (!same(mailbox.host, exact.accountID)) {
        throw new ReadFault(10, "Mismatch: Mail's index files message_id " + exact.id + " under account id " + (mailbox.host || "(none)")
            + ", not expected_account_id " + exact.accountID + ". Use the identifiers from one fresh mail.recent row.");
    }
    if (exact.messageID === "") exact.messageID = identity(text(row[1]));
    else if (identity(text(row[1])) !== identity(exact.messageID)) throw mismatch();
    const box = mailbox.scheme === "file" ? mailbox.path
        : index.root + "/" + mailbox.host + "/" + mailbox.path.split("/").filter(Boolean).map(part => part + ".mbox").join("/");
    const shard = String(Math.floor(exact.id / 1000)).split("").reverse().join("/");
    // Each mailbox keeps its messages in the store named by the index's own UUID.
    const directory = box + "/" + index.uuid + "/Data/" + shard + "/Messages/";
    let otherEmail = false;
    for (const suffix of ["emlx", "partial.emlx"]) {
        let message;
        try { message = host.files.mime({path: directory + exact.id + "." + suffix, max_text_bytes: 16 * 1024 * 1024}); }
        catch (error) {
            if (error.name === "AppError" && error.reason === "not_found") continue;
            throw error;
        }
        if (identity(message.headers["message-id"] || "") !== identity(exact.messageID)) { otherEmail = true; continue; }
        const found = mailHeader(row, exact.id, exact.messageID, readScope(input) || "inbox");
        if (found.subject.includes("=?") && message.headers.subject) found.subject = message.headers.subject;
        const from = message.headers.from;
        if (text(row[4]).includes("=?") && from) {
            const mailbox = /^"(?:\\.|[^"\\])*"\s+<([^<>]+)>$/.exec(from);
            if (mailbox && mailbox[1] === text(row[5])) found.sender = from;
        }
        if (exact.account !== null) found.expected_account = exact.account;
        for (const [key, header] of [["to", "to"], ["cc", "cc"], ["reply_to", "reply-to"]]) {
            if (message.headers[header]) found[key] = message.headers[header];
        }
        found.expected_account_id = exact.accountID;
        if (exact.position !== null) found.position = exact.position;
        found.verification = "I verified the account. Scope follows the request.";
        return Object.assign(found, bodyFields(message, offset, batch));
    }
    if (otherEmail) throw mismatch();
    throw new ReadFault(9, "No local copy of this message is on disk at its indexed mailbox. Download the message in Mail, then refresh its locator "
        + "before reading its body or attachments.");
}

function bodyFields(message, offset, batch) {
    const attachments = message.parts.filter(part => part.filename !== undefined);
    const tagEnd = /(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>/.source;
    const markup = new RegExp("<(script|style)" + tagEnd + "[\\s\\S]*?</\\1\\s*>|<!--[\\s\\S]*?(?:-->|$)|(<\\/?[a-z][\\w:.-]*)" + tagEnd, "gi");
    const parts = message.parts.filter(part => part.text !== undefined && part.filename === undefined);
    const plainGroups = new Set(parts.filter(part => part.type === "text/plain" && part.text.trim()).map(part => part.body_group));
    const blocks = [], htmls = [];
    for (const part of parts) {
        if (part.type === "message/rfc822" || (part.type === "text/plain" && plainGroups.has(part.body_group))) blocks.push(part.text);
        if (part.type === "text/html") {
            const html = part.text.replace(markup, (_, hidden, tag) => tag ? tag + ">" : "");
            htmls.push(html);
            if (!plainGroups.has(part.body_group)) blocks.push(htmlText(html));
        }
    }
    if (!blocks.length && !attachments.length) {
        throw new ReadFault(2, "The saved message could not be parsed: its local copy has incomplete or unsupported MIME content.");
    }
    const body = blocks.join("\n");
    const limit = offset + (batch ? 4000 : 16000);
    let start = body.length, stop = body.length, total = 0;
    for (const part of graphemes.segment(body)) {
        if (total === offset) start = part.index;
        if (total === limit) stop = part.index;
        total++;
    }
    const fields = {body: body.slice(start, stop), body_offset: offset, body_end: Math.min(total, limit), body_total: total,
        truncated: total > limit, attachments: attachments.map(part => ({filename: part.filename, content_type: part.type,
            size: part.bytes === undefined ? null : part.bytes, index: part.index ?? null}))};
    if (bodyOffset(fields.body_end) === null) {
        fields.body_offset_limit = lastBodyOffset;
        fields.body_remaining = total - fields.body_end;
    }
    if (message.partial) fields.body_complete = false;
    const tables = htmlTables(htmls);
    if (tables.length) fields.body_tables = tables;
    return fields;
}

function htmlText(html) {
    let out = html
        .replace(/<br\b[^>]*>|<\/(?:p|div|tr|li|h[1-6])\s*>/gi, "\n")
        .replace(/<[^>]*>/g, " ");
    const entities = {nbsp: " ", lt: "<", gt: ">", quot: "\"", apos: "'", amp: "&"};
    out = out.replace(/&(nbsp|lt|gt|quot|apos|amp|#\d+|#x[\da-f]+);/gi, (_, entity) => {
        if (entity[0] !== "#") return entities[entity.toLowerCase()];
        const value = entity[1].toLowerCase() === "x" ? parseInt(entity.slice(2), 16) : Number(entity.slice(1));
        const scalarOK = value >= 0 && value <= 0x10FFFF && !(value >= 0xD800 && value <= 0xDFFF);
        return scalarOK ? String.fromCodePoint(value) : " ";
    });
    // Marketing preheaders pad with invisible characters; they are not text.
    out = out.replace(/[­͏​-‏⁠﻿]/g, "");
    return out.split("\n").map(line => line.split(/\s+/).filter(Boolean).join(" ")).join("\n").trim();
}

function matches(pattern, value) {
    return Array.from(value.matchAll(new RegExp(pattern, "gi")), match => match.map(group => group === undefined ? "" : group));
}

/// One block (a <p> or <div> around the text) is still one line; a break or a second block is not.
function cellText(inner) {
    if (/<(br|li|tr|h[1-6])\b/i.test(inner) || inner.split("<").filter(piece => /^(p|div)\b/i.test(piece)).length > 1) return null;
    const line = htmlText(inner).split(/\s+/).filter(Boolean).join(" ");
    return line.length > 120 ? null : line;
}

/// Only bounded, uniform, single-line tables accompany the body; irregular tables remain in the body text.
function htmlTables(htmls) {
    const tables = [];
    let cells = 0;
    for (const table of htmls.flatMap(html => matches("<table\\b[^>]*>((?:(?!<table\\b)[\\s\\S])*?)</table>", html))) {
        const rows = [], heads = [];
        let simple = true;
        for (const tr of matches("<tr\\b[^>]*>([\\s\\S]*?)</tr>", table[1])) {
            const found = matches("<t(h|d)\\b[^>]*>([\\s\\S]*?)</t[hd]\\s*>", tr[1]);
            const texts = found.map(cell => cellText(cell[2]));
            if (texts.includes(null)) { simple = false; break; }
            if (texts.every(cell => cell === "")) continue;
            rows.push(texts); heads.push(found.every(cell => cell[1].toLowerCase() === "h"));
        }
        const width = rows.length ? rows[0].length : 0;
        if (!simple || rows.length < 2 || rows.length > 30 || width < 2 || width > 10 || !rows.every(row => row.length === width)
            || cells + rows.length * width > 200) continue;
        cells += rows.length * width;
        tables.push({header: heads[0], rows});
    }
    return tables;
}

/// One exact id lookup in the checked mailbox; a supplied position is observation metadata.
const exactLookup = (exact, list) => "set " + list + " to (messages of targetBox whose id is " + exact.id + ")";

function identityCheck(exact, list, fail) {
    const lines = ["if (count of " + list + ") is not 1 then return \"" + fail + "\"",
        "if (id of item 1 of " + list + ") is not " + exact.id + " then return \"" + fail + "\""];
    if (exact.messageID !== "") {
        lines.push("if ((message id of item 1 of " + list + ") as text) is not \"" + quoted(exact.messageID) + "\" then return \"" + fail + "\"");
    }
    if (exact.account !== null) {
        lines.push("if ((name of account of mailbox of item 1 of " + list + ") as text) is not \"" + quoted(exact.account) + "\" then return \"" + fail
            + "\"");
    }
    // Mail's account id is the same value the listing's account header read, so the account is checked by identity, not only by name.
    if (exact.accountID !== null) {
        lines.push("if ((id of account of mailbox of item 1 of " + list + ") as text) is not \"" + quoted(exact.accountID) + "\" then return \""
            + fail + "\"");
    }
    return lines.join("\n");
}

const UNAVAILABLE_ACCOUNT = 'error "The requested Mail account mailbox is unavailable or not unique; refresh the message locator."';

/// The locator's account inbox, by Mail's account id when the locator has one, else by account name; exactly one match, or the `miss`
/// statement runs. A locator without an account reads the combined inbox; a requested account never expands to it.
function accountInbox(exact, miss) {
    if (!exact || (exact.accountID === null && exact.account === null)) return "set targetBox to inbox";
    const test = exact.accountID !== null ? "((id of account of mb) as text) is \"" + quoted(exact.accountID) + "\""
        : "((name of account of mb) as text) is \"" + quoted(exact.account) + "\"";
    return `set targetBox to missing value
set matchingBoxes to 0
repeat with mb in (mailboxes of inbox)
    if ${test} then
        set targetBox to contents of mb
        set matchingBoxes to matchingBoxes + 1
    end if
end repeat
if matchingBoxes is not 1 then ${miss}`;
}

/// Inputs enter the lookup predicate escaped for AppleScript.
function matchWhere(subject, sender) {
    if (sender) return "(subject is \"" + quoted(subject) + "\") and (sender contains \"" + quoted(sender) + "\")";
    return "subject is \"" + quoted(subject) + "\"";
}

function mutationResult(raw, action) {
    const value = String(raw).trim();
    if (value === "0") return failed(action === "deleted" ? "mail_delete_no_match" : "no_matching_message");
    if (value === "__LOOKUP_TIMED_OUT__") return failed("mail_lookup_timed_out");
    if (value === "-2") return failed(action === "deleted" ? "mail_delete_target_changed" : "message_changed_or_moved_refresh_inbox");
    if (value === "__NO_ARCHIVE__") return failed("no_archive_mailbox");
    if (value === "__NO_TRASH__") return failed("no_trash_mailbox");
    if (value === "__ALREADY_TRASH__") return failed("message_already_in_trash");
    const bar = value.indexOf("|");
    const head = bar < 0 ? value : value.slice(0, bar), tail = bar < 0 ? null : value.slice(bar + 1);
    if (head === "-3" && tail !== null) {
        return {status: "failed", integration: "mail", reason: "several_messages_match",
            message: tail + " inbox messages have that subject, so nothing changed. Give the mail from mail.recent as message_id, "
                + "or add sender."};
    }
    const count = /^\d+$/.test(head) ? Number(head) : 0;
    if (count <= 0) return {status: "outcome_unknown", action, message: "I couldn't confirm what changed. Check Mail before trying again."};
    return {status: "completed", action, matched_count: count, subject: tail === null ? "" : tail};
}

function inboxSelector(input) {
    const refusal = inboxRefusal(input);
    if (refusal) return {refusal};
    const exact = locator(input, false);
    if ((input.message_id !== undefined || input.expected_message_id !== undefined) && !exact) return {refusal: failed("invalid_message_locator")};
    if (!exact && !scalar(input.subject)) return {refusal: failed("missing_message_selector")};
    return selector(exact, input);
}

function selector(exact, single) {
    const box = accountInbox(exact, single ? UNAVAILABLE_ACCOUNT : 'return "__MESSAGE_CHANGED__"');
    const lookup = exact ? exactLookup(exact, "hits")
        : "set hits to (messages of targetBox whose " + matchWhere(scalar(single.subject), scalar(single.sender)) + ")";
    const check = exact ? identityCheck(exact, "hits", single ? "-2" : "__MESSAGE_CHANGED__") : "";
    return {box, lookup, check, batch: single === undefined};
}

function mutationLookup(target, action) {
    const check = target.check || (action === "marked_read" ? "" : 'if n > 1 then return "-3|" & (n as text)');
    const match = target.batch ? target.check : `set n to count of hits
        if n is 0 then return "0"
        ${check}
        set firstSubject to (subject of item 1 of hits) as text`;
    return `try
    with timeout of ${target.batch ? 4 : 8} seconds
        ${target.box}
        ${target.lookup}
        ${match}
    end timeout
on error errText number errNum
    if errNum is -1712 then return "__LOOKUP_TIMED_OUT__"
    error errText number errNum
end try`;
}

function checkedWrite(action, value) {
    const verify = condition => `try
    if ${condition} then return "__OUTCOME_UNKNOWN__"
on error
    return "__OUTCOME_UNKNOWN__"
end try`;
    if (action === "mark_read" || action === "flagged") {
        const field = action === "mark_read" ? "read status" : "flagged status";
        const flag = action === "mark_read" || value === true ? "true" : "false";
        return `set ${field} of msg to ${flag}
${verify("(" + field + " of msg) is not " + flag)}`;
    }
    if (action === "archive") return `set archiveBox to missing value
try
    set archiveBox to mailbox "Archive" of account of mailbox of msg
end try
if archiveBox is missing value then return "__NO_ARCHIVE__"
move msg to archiveBox
${verify("(mailbox of msg) is not archiveBox")}`;
    if (action === "trash") return `move msg to trashBox
${verify("(mailbox of msg) is not trashBox")}`;
    throw new Error("Unknown Mail write");
}

function manage(input, action, body) {
    const target = inboxSelector(input);
    if (target.refusal) return target.refusal;
    const source = `${mutationLookup(target, action)}
${body}
return (n as text) & "|" & firstSubject
`;
    try { return mutationResult(mailScript(source, false), action); } catch (error) { return appFailure(error); }
}

function markRead(input) {
    if (input.messages !== undefined) return batch(input, true);
    return manage(input, "marked_read", `repeat with msg in hits
    ${checkedWrite("mark_read")}
end repeat`);
}

function archive(input) {
    return manage(input, "archived", `set msg to item 1 of hits
${checkedWrite("archive")}`);
}

// Mail's delete can be permanent under account settings.
function remove(input) {
    return manage(input, "deleted", `set msg to item 1 of hits
set trashBox to missing value
try
    with timeout of 6 seconds
        set messageAccountID to id of account of mailbox of msg
        set trashMailboxes to mailboxes of trash mailbox
        repeat with mb in trashMailboxes
            set trashAccountID to id of account of mb
            if trashAccountID is messageAccountID then
                set trashBox to contents of mb
                exit repeat
            end if
        end repeat
        if trashBox is missing value then return "__NO_TRASH__"
        if (mailbox of msg) is trashBox then return "__ALREADY_TRASH__"
    end timeout
on error errText number errNum
    if errNum is -1712 then return "__LOOKUP_TIMED_OUT__"
    error errText number errNum
end try
try
    with timeout of 8 seconds
        ${checkedWrite("trash")}
    end timeout
on error errText number errNum
    if errNum is -1712 then return "__OUTCOME_UNKNOWN__"
    error errText number errNum
end try`);
}

/// One bounded job over selected identities. Completed receipts are kept when cancellation or an uncertain script stops the remaining work; nothing
/// is replayed.
function batch(input, effects) {
    const markReadOnly = effects && input.messages !== undefined;
    const key = markReadOnly ? "messages" : "items";
    const keys = Object.keys(input).filter(name => name !== "__session_id");
    const items = input[key];
    if (keys.length !== 1 || keys[0] !== key || !Array.isArray(items) || items.length < 1 || items.length > (markReadOnly ? 50 : 10)) {
        return failed("invalid_mail_batch");
    }
    const deadline = Date.now() + 45000;
    let index;
    const readStore = () => index ?? (index = store());
    const receipts = [], seen = new Set(), identityKeys = IDENTITY.concat(["name"]);
    const actionKeys = ["mark_read", "flagged", "archive"];
    const allowed = identityKeys.concat(effects ? actionKeys : ["body_offset"]);
    let stopped = false;
    items.forEach((given, at) => {
        const receipt = {index: at}, item = Number.isInteger(given) ? {message_id: given} : given;
        if (!item || typeof item !== "object" || Array.isArray(item)) {
            receipts.push(Object.assign(receipt, {status: "failed", reason: "invalid_message_locator"}));
            return;
        }
        const row = Object.fromEntries(Object.entries(item).filter(([name]) => name === "binding_error"
            || (markReadOnly ? identityKeys.includes(name) && name !== "name" : allowed.includes(name))));
        if (markReadOnly) row.mark_read = true;
        if (row.binding_error !== undefined) {
            receipts.push(Object.assign(receipt, {status: "failed", reason: "invalid_mail_batch_item", detail: row.binding_error}));
            return;
        }
        for (const name of identityKeys) if (row[name] !== undefined) receipt[name] = row[name];
        receipt.requested = Object.fromEntries(Object.entries(row).filter(([name]) => actionKeys.concat(["body_offset"]).includes(name)));
        const scope = row.scope !== undefined ? row.scope : "inbox";
        const offset = bodyOffset(row.body_offset);
        const validActions = ["mark_read", "archive"].every(name => row[name] === undefined || row[name] === true)
            && [undefined, true, false].includes(row.flagged) && actionKeys.some(name => row[name] !== undefined);
        const named = scalar(row.name);
        const exact = locator(row, !effects);
        if (!Number.isInteger(row.message_id) || row.message_id <= 0 || !(row.name === undefined || (named !== null && named.startsWith("mail.") && named.length <= 32))
            || !exact || exact.account !== (row.expected_account ?? null) || !(scope === "inbox" || (!effects && scope === "sent"))
            || offset === null || (effects && !validActions)) {
            receipts.push(Object.assign(receipt, {status: "failed", reason: "invalid_mail_batch_item"}));
            return;
        }
        const key = JSON.stringify([String(row.message_id), row.expected_account, scope === "sent" ? "sent" : "inbox"]);
        if (seen.has(key)) {
            receipts.push(Object.assign(receipt, {status: "failed", reason: "duplicate_mail_batch_item"}));
            return;
        }
        seen.add(key);
        receipt.scope = scope;
        if (stopped || Date.now() >= deadline) {
            stopped = true;
            receipts.push(Object.assign(receipt, {status: "not_attempted", reason: "batch_stopped"}));
            return;
        }
        if (effects) {
            const actions = {};
            for (const action of actionKeys) {
                if (row[action] === undefined) continue;
                if (stopped || Date.now() >= deadline) {
                    stopped = true;
                    actions[action] = {status: "not_attempted"};
                    continue;
                }
                const result = batchMutation(exact, action, row[action]);
                actions[action] = result;
                if (["outcome_unknown", "denied"].includes(result.status) || result.reason === "cancelled") stopped = true;
                // A refused action does not authorize later effects on this item.
                if (result.status !== "completed") {
                    for (const remaining of actionKeys) {
                        if (row[remaining] !== undefined && actions[remaining] === undefined) actions[remaining] = {status: "not_attempted"};
                    }
                    break;
                }
            }
            const states = Object.values(actions).map(action => action.status);
            receipt.actions = actions;
            receipt.status = states.every(state => state === "completed") ? "completed" : states.includes("outcome_unknown") ? "outcome_unknown"
                : states.includes("completed") ? "partial" : "failed";
        } else {
            try {
                Object.assign(receipt, fileRead(row, true, offset, readStore));
                receipt.status = "completed";
            } catch (error) {
                const envelope = faultEnvelope(error);
                receipt.status = "failed";
                receipt.error = envelope.error;
                stopped = true;
            }
        }
        receipts.push(receipt);
    });
    const completed = receipts.filter(row => row.status === "completed").length;
    const uncertain = receipts.some(row => row.status === "outcome_unknown");
    return {status: uncertain ? "outcome_unknown" : completed === items.length ? "completed" : "partial", integration: "mail", count: items.length,
        completed_count: completed, items: receipts};
}

function batchMutation(exact, action, value) {
    const source = `${mutationLookup(selector(exact), action)}
set msg to item 1 of hits
try
    with timeout of 4 seconds
        ${checkedWrite(action, value)}
    end timeout
on error
    return "__OUTCOME_UNKNOWN__"
end try
return "1|"
`;
    let raw;
    try { raw = mailScript(source, false); }
    catch (error) {
        if (error.name === "AppError" && error.reason === "cancelled") return {status: "not_attempted", reason: "cancelled"};
        const answer = answered(error), receipt = error.receipt || {};
        if (!answer || ["denied", "needs_consent"].includes(receipt.reason)) return appFailure(error);
        return {status: "outcome_unknown", error: answer.message};
    }
    if (raw === "__MESSAGE_CHANGED__") return failed("message_changed_or_moved_refresh_inbox");
    return mutationResult(raw, action);
}

function carrying(message, files) {
    return files.map((_, at) => "tell content of " + message + " to make new attachment with properties {file name:(item " + (at + 1)
        + " of carried_files)} at after the last paragraph").join("\n");
}

function choosingSender(from) {
    if (from === "") return "";
    return `set fromAddress to ""
set fromMatches to 0
repeat with acct in (accounts whose enabled is true)
    set ownAddresses to {}
    try
        set ownAddresses to (email addresses of acct) as list
    end try
    set chosen to ""
    repeat with own in ownAddresses
        if (own as text) is "${quoted(from)}" then set chosen to own as text
    end repeat
    if chosen is "" and (count of ownAddresses) > 0 and (((id of acct) as text) is "${quoted(from)}" or ((name of acct) as text) is "${quoted(from)}") then
        set chosen to (item 1 of ownAddresses) as text
    end if
    if chosen is not "" then
        set fromMatches to fromMatches + 1
        set fromAddress to chosen
    end if
end repeat
if fromMatches is not 1 then return "__FROM_NOT_FOUND__"`;
}

function sentBy(message, from) {
    return `${from === "" ? "" : `set sender of ${message} to fromAddress
if ((sender of ${message}) as text) does not contain fromAddress then
    close ${message} saving no
    return "__FROM_NOT_TAKEN__"
end if`}
set sentFrom to ""
set sentAccount to ""
set sentAccountID to ""
try
    set sentFrom to (sender of ${message}) as text
    set matchesFound to {}
    repeat with acct in (accounts whose enabled is true)
        repeat with own in ((email addresses of acct) as list)
            if sentFrom is (own as text) or sentFrom contains ("<" & (own as text) & ">") then
                set end of matchesFound to {(name of acct) as text, (id of acct) as text}
                exit repeat
            end if
        end repeat
    end repeat
    if (count of matchesFound) is 1 then set {sentAccount, sentAccountID} to item 1 of matchesFound
end try`;
}

const roles = ["to", "cc", "bcc"];

function recipientsOf(message) {
    return roles.map(role => `set ${role}List to missing value
try
    set ${role}List to address of every ${role} recipient of ${message}
end try`).join("\n") + "\nset addressed to {toList, ccList, bccList}";
}

function recipients(lists) {
    return roles.map((_, i) => {
        const list = Array.isArray(lists) && lists[i];
        if (!Array.isArray(list) || !list.every(a => typeof a === "string" && bareAddress(a))) return null;
        return list.map(bareAddress);
    });
}

function bareAddress(value) { return (/<([^<>]+)>\s*$/.exec(value) || [null, value])[1].trim(); }

function sameAddresses(left, right) {
    if (left.length !== right.length) return false;
    const sorted = values => values.slice().sort();
    const expected = sorted(left);
    return sorted(right).every((address, i) => address === expected[i]);
}

function messageID(value) {
    if (typeof value !== "string") return null;
    const id = identity(value);
    return id && !/[<>\s]/.test(id) && [id, "<" + id + ">"].includes(value.trim()) ? id : null;
}

function matchingCopy(copies, outgoing, sent, parent) {
    if (!Array.isArray(copies) || outgoing.some(list => !list) || !outgoing.some(list => list.length)) return null;
    let match = null;
    for (const copy of copies) {
        if (!Array.isArray(copy)) return null;
        const [id, lists, files, from, parents] = copy;
        const actual = recipients(lists);
        if (sent && typeof from !== "string") return null;
        if (sent && !same(bareAddress(from), sent.from)) continue;
        const blindUnknown = sent && (!Array.isArray(lists?.[2]) || !lists[2].length);
        const checked = blindUnknown ? actual.slice(0, 2) : actual;
        if (checked.some((list, i) => list && !sameAddresses(list, outgoing[i]))) continue;
        if (checked.includes(null)) return null;
        if (sent || (Array.isArray(parents) && parents.length)) {
            if (!Array.isArray(parents) || parents.length > 1) return null;
            const answerTo = parents.length ? messageID(parents[0]) : "";
            if (answerTo === null || parent === null || (parent && !answerTo)) return null;
            if (parent !== answerTo) continue;
        }
        const verifiedID = sent ? messageID(id) : Number.isSafeInteger(id) && id > 0 ? id : null;
        if (!verifiedID || verifiedID === parent || match) return null;
        match = {id: verifiedID, files, blindUnknown};
    }
    return match;
}

function copyDetails(send) {
    return `set savedBody to content of savedMsg as text
considering case
    set bodyMatches to ((paragraphs of savedBody) is (paragraphs of sentBody)) or ((paragraphs of savedBody) is (paragraphs of (sentBody & linefeed)))
end considering
if bodyMatches then
    ${recipientsOf("savedMsg")}
    set filesSeen to missing value
    try
        set filesSeen to count of mail attachments of savedMsg
    end try
    try
        set parentIDs to {}
        repeat with parentHeader in (headers of savedMsg whose name is "In-Reply-To")
            set end of parentIDs to content of parentHeader
        end repeat
    on error
        set parentIDs to missing value
    end try
    set end of copies to {${send ? "message id" : "id"} of savedMsg, addressed, filesSeen, ${send ? "sender of savedMsg" : "missing value"}, parentIDs}
end if`;
}

function saveDraft() {
    return `set sentBody to content of outgoingMsg as text
save outgoingMsg
set copies to {}
try
    repeat with savedMsg in (messages of drafts mailbox whose subject is sentSubject)
        if (id of savedMsg) is not in priorDraftIDs then
            ${copyDetails(false)}
        end if
    end repeat
on error
    set copies to missing value
end try
return {"draft", envelope, copies}`;
}

function newestRow() {
    try {
        const index = store();
        const row = query(index, "SELECT coalesce(max(ROWID), 0) FROM messages", [], 1)[0]?.[0];
        return index.uuid && Number.isSafeInteger(row) ? {index, row} : null;
    } catch (error) {
        if (error.name !== "AppError" || error.reason === "cancelled") throw error;
        return null;
    }
}

function sentAs(before, sent, outgoing, parent, body) {
    if (!before || !sent.expected_account_id || !sent.from || parent === null) return null;
    try {
        const ids = query(before.index, "SELECT m.ROWID FROM messages m JOIN subjects s ON s.ROWID = m.subject "
            + "JOIN addresses a ON a.ROWID = m.sender WHERE m.ROWID > ?1 AND lower(a.address) = lower(?2) "
            + "AND coalesce(m.subject_prefix, '') || coalesce(s.subject, '') = ?3 AND m.deleted = 0 "
            + "AND (SELECT CAST(value AS TEXT) FROM properties WHERE key = 'UUID') = ?4",
            [before.row, sent.from, sent.subject, before.index.uuid], 1000).map(row => row[0]);
        if (!ids.length || !ids.every(Number.isSafeInteger)) return null;
        const copies = mailScript(`
set copies to {}
set sentBody to "${quoted(body)}"
repeat with mb in (mailboxes of sent mailbox)
    if ((id of account of mb) as text) is "${quoted(sent.expected_account_id)}" then
        repeat with candidate in {${ids.join(", ")}}
            set candidateID to contents of candidate
            repeat with savedMsg in (messages of mb whose id is candidateID)
                ${copyDetails(true)}
            end repeat
        end repeat
    end if
end repeat
return copies`, true);
        return matchingCopy(copies, outgoing, sent, parent);
    } catch (error) {
        if (error.name !== "AppError" || error.reason === "cancelled") throw error;
        return null;
    }
}

function deliver(input, send, setup, reply) {
    const files = strings(input.files), from = (scalar(input.from) || "").trim();
    const source = `
${choosingSender(from)}
${send ? "" : "set priorDraftIDs to id of every message of drafts mailbox"}
${setup}
${sentBy("outgoingMsg", from)}
${carrying("outgoingMsg", files)}
set sentSubject to subject of outgoingMsg as text
${recipientsOf("outgoingMsg")}
set envelope to {sentFrom, sentAccount, sentAccountID, sentSubject, addressed, parentID}
${send ? `set sendOK to send outgoingMsg
if sendOK is true then return {"sent", envelope}
if sendOK is false then return {"refused", envelope}
return {"unknown", envelope}` : saveDraft()}
`;
    const before = send ? newestRow() : null;
    let raw;
    try { raw = mailScript(source, false, files); } catch (error) {
        const failure = appFailure(error);
        if (input.bcc !== undefined && failure.error) failure.error = "Mail reported an error. Check Mail before repeating the action.";
        return failure;
    }
    if (raw === "__FROM_NOT_FOUND__") return failed("from_not_found");
    if (raw === "__FROM_NOT_TAKEN__") return failed("from_not_taken");
    if (raw === "-2") return failed("message_changed_or_ambiguous_refresh_inbox");
    if (raw === "0") return failed("no_matching_message");
    const [state, envelope, copies] = Array.isArray(raw) ? raw : [];
    const [sender, account, accountID, subject, lists, original] = Array.isArray(envelope) ? envelope : [];
    const parent = reply ? messageID(original) : "";
    const outgoing = recipients(lists), [to, cc, bcc] = outgoing;
    const result = {subject, to, cc, bcc_count: bcc ? bcc.length : null};
    if (typeof sender === "string" && sender) result.from = bareAddress(sender);
    if (accountID) result.expected_account_id = accountID;
    if (account) result[send ? "expected_account" : "account"] = account;
    if (send && state === "refused") return Object.assign(result, failed("mail_refused_send"), {accepted: false});
    if (state !== (send ? "sent" : "draft")) {
        return Object.assign(result, {status: "outcome_unknown", integration: "mail", effects: "unknown", reason: "unexpected_mail_result",
            message: send ? "I couldn't confirm acceptance. Check Sent and Outbox before sending again." : "Check Drafts before saving again."});
    }
    if (files.length) result.files = files;
    if (send) {
        const seen = sentAs(before, result, outgoing, parent, input.body);
        Object.assign(result, {status: "completed", action: reply ? "sent_reply" : "sent", accepted: true,
            expected_message_id: seen ? seen.id : null, sent_copy: !seen ? "unknown" : seen.blindUnknown ? "To/Cc match, Bcc unknown" : "matched"});
        if (!seen) result.id_note = "I couldn't identify the Sent copy. Don't resend.";
        if (files.length && (!seen || !Number.isInteger(seen.files) || seen.files < files.length)) {
            result.files_note = "I handed the files to Mail but couldn't verify all of them in Sent.";
        }
    } else {
        const saved = matchingCopy(copies, outgoing, null, parent);
        result.saved_in = "Apple Mail → Drafts";
        if (!saved) return Object.assign(result, {status: "outcome_unknown", action: "draft_save_unconfirmed",
            message: "I couldn't verify one new draft. Check Drafts before saving again."});
        Object.assign(result, {status: "completed", action: "draft_saved", created: true, draft_id: String(saved.id), message_id: saved.id,
            verification: "Subject, To, Cc, Bcc and body checked."});
        if (files.length) {
            if (Number.isInteger(saved.files)) result.files_seen = saved.files;
            if (!(result.files_seen >= files.length)) result.files_note = "I couldn't verify every file. Check Drafts before sending.";
        }
    }
    return result;
}

function compose(input, send) {
    if (!strings(input.to).length) return failed("missing_to");
    const subject = scalar(input.subject);
    if (subject === null) return failed("missing_compose_subject");
    const body = scalar(input.body);
    if (body === null) return failed("missing_body");
    const addresses = roles.flatMap(role => strings(input[role]).map(address =>
        `make new ${role} recipient at end of ${role} recipients with properties {address:"${quoted(address)}"}`));
    return deliver(input, send, `set parentID to ""
set outgoingMsg to make new outgoing message with properties {subject:"${quoted(subject)}", content:"${quoted(body)}", visible:false}
tell outgoingMsg
    ${addresses.join("\n    ")}
end tell`, false);
}

function respond(input, send) {
    const target = inboxSelector(input);
    if (target.refusal) return target.refusal;
    const body = scalar(input.body);
    if (!body) return failed("missing_body");
    const all = input.reply_all;
    const replyAll = typeof all === "boolean" ? all : typeof all === "string" ? ["true", "1", "yes"].includes(all.toLowerCase())
        : typeof all === "number" ? all !== 0 : false;
    return deliver(input, send, `${target.box}
with timeout of 8 seconds
    ${target.lookup}
end timeout
if (count of hits) is 0 then return "0"
if (count of hits) is not 1 then return "-2"
set originalMsg to first item of hits
${target.check}
set parentID to missing value
try
    set parentID to message id of originalMsg
end try
set outgoingMsg to reply originalMsg opening window false ${replyAll ? "with reply to all" : "without reply to all"}
set content of outgoingMsg to "${quoted(body)}"`, true);
}

function draft(input) {
    const result = input.to !== undefined ? compose(input, false) : respond(input, false);
    if (!result || typeof result !== "object") return result;
    if (result.effects === "none") return Object.assign({}, result, {created: false});
    if (!["completed", "outcome_unknown", "unknown"].includes(result.status)) return result;
    return Object.assign({}, result, {next_call: {tool: "app", input: {action: "mail.recent", args: {mailbox: "drafts"}}}});
}

// MARK: door

const VERBS = {
    "mail.recent": recent,
    "mail.search": search,
    "mail.senders": senders,
    "mail.read": input => batch(input, false),
    "mail.triage": input => batch(input, true),
    "mail.mark_read": markRead,
    "mail.archive": archive,
    "mail.delete": remove,
    "mail.send": input => compose(input, true),
    "mail.reply": input => respond(input, true),
    "mail.draft": draft
};

function run(input) {
    const args = Object.assign({}, input);
    delete args.verb;
    if (args.message_id && typeof args.message_id === "object") {
        const row = args.message_id;
        for (const field of IDENTITY) if (row[field] !== undefined) args[field] = row[field];
    }
    const verb = VERBS[input.verb];
    if (!verb) return failed("unknown_verb", "native-mail answers " + Object.keys(VERBS).join(", ") + ".");
    let answer;
    try { answer = recovered(verb(args)); }
    catch (error) { answer = recovered(faultEnvelope(error)); }
    return attributed(answer);
}

function attributed(answer) {
    if (!answer || typeof answer !== "object") return answer;
    const read = (answer.messages || answer.items || []).filter(row => row.subject !== undefined).map(row => row.sender || "an unnamed sender");
    const whose = answer.senders ? ["mail senders"] : Array.from(new Set(read), sender => "mail from " + sender);
    return Object.assign({}, answer, {whose});
}
