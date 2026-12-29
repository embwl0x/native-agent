// Blueprint: | `zip.js` | Bounded ZIP directory and member decoding |
var SenseZip = (() => {
    const fail = NativeKit.fail, limit = 32 * 1024 * 1024;
    function u16(b, p) { if (p + 2 > b.length) fail("Truncated ZIP integer"); return b[p] | b[p + 1] << 8; }
    function u32(b, p) { return (u16(b, p) + u16(b, p + 2) * 65536) >>> 0; }
    const max16 = 0xffff, max32 = 0xffffffff;
    function u64(b, p) {
        const value = u32(b, p) + u32(b, p + 4) * 4294967296;
        if (!Number.isSafeInteger(value)) fail("ZIP64 integer exceeds reader range");
        return value;
    }
    function directory(data, end) {
        let disk = u16(data, end + 4), firstDisk = u16(data, end + 6), onDisk = u16(data, end + 8);
        let count = u16(data, end + 10), directorySize = u32(data, end + 12), start = u32(data, end + 16);
        const required = [disk, firstDisk, onDisk, count].includes(max16) || directorySize === max32 || start === max32;
        const locator = end - 20;
        if (required || (locator >= 0 && u32(data, locator) === 0x07064b50 && start + directorySize !== end)) {
            if (locator < 0 || u32(data, locator) !== 0x07064b50) fail("Missing ZIP64 locator");
            if (u32(data, locator + 4) !== 0 || u32(data, locator + 16) !== 1) fail("Multi-disk ZIP64 is unsupported");
            end = u64(data, locator + 8);
            if (end > locator - 56 || u32(data, end) !== 0x06064b50
                || u64(data, end + 4) !== locator - end - 12) fail("Invalid ZIP64 end record");
            function checked(classic, marker, extended) {
                if (classic !== marker && classic !== extended) fail("ZIP and ZIP64 directory records disagree");
                return extended;
            }
            disk = checked(disk, max16, u32(data, end + 16));
            firstDisk = checked(firstDisk, max16, u32(data, end + 20));
            onDisk = checked(onDisk, max16, u64(data, end + 24));
            count = checked(count, max16, u64(data, end + 32));
            directorySize = checked(directorySize, max32, u64(data, end + 40));
            start = checked(start, max32, u64(data, end + 48));
        }
        if (disk || firstDisk || onDisk !== count) fail("Multi-disk ZIP is unsupported");
        if (count > 8000 || start + directorySize > end) fail("Invalid or excessive ZIP directory");
        return { count, start, directorySize };
    }
    function zip64Extra(data, begin, end) {
        let field;
        for (let p = begin; p < end;) {
            if (end - p < 4) fail("Truncated ZIP extra field");
            const tag = u16(data, p), length = u16(data, p + 2);
            p += 4;
            if (length > end - p) fail("Invalid ZIP extra field length");
            if (tag === 0x0001) {
                if (field) fail("Duplicate ZIP64 extra field");
                field = { p, end: p + length };
            }
            p += length;
        }
        return field;
    }
    function extended(data, field, width) {
        if (!field || width > field.end - field.p) fail("Missing ZIP64 entry field");
        const value = width === 4 ? u32(data, field.p) : u64(data, field.p);
        field.p += width;
        return value;
    }
    const {inflate, crc32} = sense.bytes;
    function open(data) {
        let end = -1;
        for (let p = data.length - 22; p >= Math.max(0, data.length - 65557); p--) {
            if (u32(data, p) === 0x06054b50 && p + 22 + u16(data, p + 20) === data.length) { end = p; break; }
        }
        if (end < 0) fail("Not a ZIP archive (directory-style packages must be supplied as ZIP bytes)");
        const { count, start, directorySize } = directory(data, end);
        const entries = new Map(); let p = start, inflated = 0;
        for (let n = 0; n < count; n++) {
            if (p + 46 > start + directorySize) fail("Truncated ZIP central directory");
            if (u32(data, p) !== 0x02014b50) fail("Invalid ZIP central directory");
            const flags = u16(data, p + 8), method = u16(data, p + 10), crc = u32(data, p + 16);
            const packed = u32(data, p + 20), size = u32(data, p + 24), nl = u16(data, p + 28), el = u16(data, p + 30), cl = u16(data, p + 32);
            const offset = u32(data, p + 42), next = p + 46 + nl + el + cl;
            if (next > start + directorySize) fail("Invalid ZIP entry bounds");
            const entry = { flags, method, crc, packed, size, offset };
            let disk = u16(data, p + 34);
            const field = zip64Extra(data, p + 46 + nl, next - cl);
            if (size === max32) entry.size = extended(data, field, 8);
            if (packed === max32) entry.packed = extended(data, field, 8);
            if (offset === max32) entry.offset = extended(data, field, 8);
            if (disk === max16) disk = extended(data, field, 4);
            if (field && field.p !== field.end) fail("Unexpected ZIP64 central fields");
            if (disk || entry.offset > start - 30 || entry.packed > start - 30 - entry.offset) fail("Invalid ZIP entry bounds");
            const name = NativeKit.utf8(data.subarray(p + 46, p + 46 + nl));
            if (name.startsWith("/") || name.includes("\\") || name.includes("\0") || name.split("/").some(s => s === ".." || s === ".")) fail("Unsafe ZIP path");
            if (entries.has(name)) fail("Duplicate ZIP path: " + name);
            if (flags & 1 || flags & 64) fail("Encrypted ZIP is unsupported");
            entries.set(name, entry); p = next;
        }
        if (p !== start + directorySize) fail("ZIP directory size mismatch");
        function get(name) {
            const e = entries.get(name);
            if (!e) fail("Missing ZIP entry: " + name);
            if (e.size > limit) fail("ZIP entry exceeds 32 MiB: " + name);
            inflated += e.size;
            if (inflated > 128 * 1024 * 1024) fail("ZIP read exceeds 128 MiB expansion limit");
            if (u32(data, e.offset) !== 0x04034b50 || u16(data, e.offset + 8) !== e.method || u16(data, e.offset + 6) !== e.flags) fail("ZIP local header mismatch");
            const nl = u16(data, e.offset + 26), el = u16(data, e.offset + 28), begin = e.offset + 30 + nl + el;
            if (NativeKit.utf8(data.subarray(e.offset + 30, e.offset + 30 + nl)) !== name || begin + e.packed > start) fail("ZIP local entry bounds mismatch");
            const size = u32(data, e.offset + 22), packedSize = u32(data, e.offset + 18);
            const field = zip64Extra(data, begin - el, begin);
            const agrees = (local, central) => local === central || ((e.flags & 8) && local === 0);
            if ((size !== max32 && !agrees(size, e.size)) || (packedSize !== max32 && !agrees(packedSize, e.packed))) {
                fail("ZIP local sizes disagree with directory");
            }
            if (field || size === max32 || packedSize === max32) {
                const wideSize = extended(data, field, 8), widePacked = extended(data, field, 8);
                if (!agrees(wideSize, e.size) || !agrees(widePacked, e.packed) || field.p !== field.end) fail("Invalid ZIP64 local sizes");
            }
            const packed = data.subarray(begin, begin + e.packed);
            const result = e.method === 0 ? packed : e.method === 8 ? inflate(packed, e.size) : fail("Unsupported ZIP compression: " + e.method);
            if (result.length !== e.size || crc32(result) !== e.crc) fail("ZIP checksum mismatch: " + name);
            sense.progress();
            return result;
        }
        return { names: Array.from(entries.keys()), has: name => entries.has(name), get, text: name => NativeKit.textBytes(get(name)) };
    }
    return { open, inflate, u16, u32 };
})();
