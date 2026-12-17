const std = @import("std");
const List = std.ArrayList;

pub const BUILD_VERSION = "dev";
pub const UA = "qany/1.0 (+personal CLI search; keyless web)";
pub const ACCEPT = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8";
pub const GH_JSON = "application/vnd.github+json";

pub threadlocal var g_alloc: std.mem.Allocator = undefined;
pub var g_client: std.http.Client = undefined;
pub var g_marg_key: []const u8 = "";
pub var g_last_fetch_status: u32 = 0;
pub var g_marg_explicit: bool = false;
pub var g_any_ok: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

pub const Res = struct {
    title: []const u8,
    url: []const u8,
    snippet: []const u8,
    key: []const u8,
    score: f32 = 0,
};

pub fn lower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}
pub fn eqlCi(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
pub fn startsWithCi(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and eqlCi(s[0..prefix.len], prefix);
}
fn upper(c: u8) u8 {
    return std.ascii.toUpper(c);
}
fn minOpt(a: ?usize, b: ?usize) ?usize {
    if (a) |av| {
        if (b) |bv| return @min(av, bv);
        return av;
    }
    return b;
}
fn findFrom(hay: []const u8, from: usize, limit: usize, ch: u8) ?usize {
    if (from >= limit) return null;
    const rel = std.mem.indexOfScalar(u8, hay[from..limit], ch) orelse return null;
    return from + rel;
}
fn searchAnchored(hay: []const u8, needle: []const u8, first_pos: usize, limit: usize, anchor_offset: usize) ?usize {
    const lo = lower(needle[anchor_offset]);
    const up = upper(needle[anchor_offset]);
    var pos = first_pos;
    var next_lo = findFrom(hay, pos, limit, lo);
    if (lo == up) {
        while (next_lo) |cand| {
            const cand_start = cand - anchor_offset;
            if (eqlCi(hay[cand_start..][0..needle.len], needle)) return cand_start;
            pos = cand + 1;
            next_lo = findFrom(hay, pos, limit, lo);
        }
        return null;
    }
    var next_up: ?usize = null;
    var up_valid = false;
    var up_absent_to: usize = pos;
    while (true) {
        var cand: usize = undefined;
        if (!up_valid and !(next_lo != null and next_lo.? < up_absent_to)) {
            const search_from = @max(pos, up_absent_to);
            const bound = if (next_lo) |n| @min(limit, n + 1 + 4096) else limit;
            if (search_from >= bound and next_lo == null) return null;
            next_up = findFrom(hay, search_from, bound, up);
            up_absent_to = bound;
            if (next_up != null) {
                up_valid = true;
            } else if (next_lo == null) {
                return null;
            }
        }
        if (up_valid) {
            cand = minOpt(next_lo, next_up) orelse return null;
        } else {
            cand = next_lo orelse return null;
        }
        const cand_start = cand - anchor_offset;
        if (eqlCi(hay[cand_start..][0..needle.len], needle)) return cand_start;
        pos = cand + 1;
        if (next_lo != null and next_lo.? == cand) {
            next_lo = findFrom(hay, pos, limit, lo);
        } else {
            up_valid = false;
            next_up = null;
            up_absent_to = pos;
        }
    }
}
pub fn indexOfCi(hay: []const u8, needle: []const u8, start: usize) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    const last_start = hay.len - needle.len;
    if (start > last_start) return null;
    var anchor: usize = 0;
    for (needle, 0..) |c, idx| {
        if (!std.ascii.isAlphabetic(c) and c != ' ') {
            anchor = idx;
            break;
        }
    }
    const limit = last_start + anchor + 1;
    return searchAnchored(hay, needle, start + anchor, limit, anchor);
}
pub fn containsCi(hay: []const u8, needle: []const u8) bool {
    return indexOfCi(hay, needle, 0) != null;
}
pub fn lastIndexOf(hay: []const u8, needle: []const u8, before: usize) ?usize {
    const lim = @min(before, hay.len);
    if (lim < needle.len) return null;
    var i = lim - needle.len;
    while (true) {
        if (std.mem.eql(u8, hay[i..][0..needle.len], needle)) return i;
        if (i == 0) return null;
        i -= 1;
    }
}
pub fn trim(s: []const u8) []const u8 {
    var a: usize = 0;
    var b = s.len;
    while (a < b and std.ascii.isWhitespace(s[a])) a += 1;
    while (b > a and std.ascii.isWhitespace(s[b - 1])) b -= 1;
    return s[a..b];
}
pub fn isAlnum(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}
pub fn containsAnyCi(hay: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (containsCi(hay, p)) return true;
    }
    return false;
}
pub fn startsWithAnyCi(s: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (startsWithCi(s, p)) return true;
    }
    return false;
}
pub fn containsAny(hay: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (std.mem.indexOf(u8, hay, p) != null) return true;
    }
    return false;
}
pub fn anyInList(terms: []const []const u8, list: []const []const u8) bool {
    for (terms) |t| {
        for (list) |w| {
            if (eqlCi(t, w)) return true;
        }
    }
    return false;
}
pub fn inList(list: []const []const u8, name: []const u8) bool {
    for (list) |t| {
        if (eqlCi(t, name)) return true;
    }
    return false;
}
pub fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}
pub fn anyDigit(s: []const u8) bool {
    for (s) |c| {
        if (c >= '0' and c <= '9') return true;
    }
    return false;
}
pub const Tok = struct { tok: []const u8, start: usize };
pub fn nextTok(text: []const u8, pos: *usize) ?Tok {
    while (pos.* < text.len and !isAlnum(text[pos.*])) pos.* += 1;
    if (pos.* >= text.len) return null;
    const st = pos.*;
    while (pos.* < text.len and isAlnum(text[pos.*])) pos.* += 1;
    return .{ .tok = text[st..pos.*], .start = st };
}
pub fn verOrd(a: [3]u32, b: [3]u32) std.math.Order {
    for (0..3) |i| {
        if (a[i] != b[i]) return std.math.order(a[i], b[i]);
    }
    return .eq;
}
pub fn verMax(a: [3]u32, b: [3]u32) [3]u32 {
    return if (verOrd(a, b) == .lt) b else a;
}
pub fn extractVersion(query: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < query.len) : (i += 1) {
        if (!std.ascii.isDigit(query[i])) continue;
        var j = i;
        while (j < query.len and std.ascii.isDigit(query[j])) j += 1;
        if (j >= query.len or query[j] != '.' or j + 1 >= query.len or !std.ascii.isDigit(query[j + 1])) {
            i = j;
            continue;
        }
        var k = j + 1;
        while (k < query.len and std.ascii.isDigit(query[k])) k += 1;
        if (k < query.len and query[k] == '.' and k + 1 < query.len and std.ascii.isDigit(query[k + 1])) {
            k += 1;
            while (k < query.len and std.ascii.isDigit(query[k])) k += 1;
        }
        return query[i..k];
    }
    return null;
}
pub fn versionParts(s: []const u8) [3]u32 {
    var out = [_]u32{ 0, 0, 0 };
    const v = extractVersion(s) orelse return out;
    var it = std.mem.splitScalar(u8, v, '.');
    var i: usize = 0;
    while (it.next()) |p| {
        if (i < 3) out[i] = std.fmt.parseInt(u32, p, 10) catch 0;
        i += 1;
    }
    return out;
}
pub fn collapseWs(s: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
    var first = true;
    while (it.next()) |t| {
        if (!first) try out.append(g_alloc, ' ');
        first = false;
        try out.appendSlice(g_alloc, t);
    }
    return out.items;
}
pub fn truncateWords(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    const cut = std.mem.lastIndexOfScalar(u8, s[0..max], ' ') orelse max;
    return s[0..cut];
}
pub fn percentEncode(input: []const u8, for_path: bool) ![]const u8 {
    const hex = "0123456789ABCDEF";
    var out: List(u8) = .empty;
    for (input) |c| {
        const unreserved = isAlnum(c) or c == '-' or c == '_' or c == '.' or c == '~';
        if (c == ' ' and !for_path) {
            try out.append(g_alloc, '+');
        } else if (c == ' ' and for_path) {
            try out.append(g_alloc, '_');
        } else if (unreserved or (for_path and (c == '(' or c == ')' or c == '\'' or c == ','))) {
            try out.append(g_alloc, c);
        } else {
            try out.append(g_alloc, '%');
            try out.append(g_alloc, hex[c >> 4]);
            try out.append(g_alloc, hex[c & 15]);
        }
    }
    return out.items;
}
pub fn percentDecode(input: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '%' and i + 2 < input.len) {
            const h1 = hexVal(input[i + 1]) orelse return try g_alloc.dupe(u8, input);
            const h2 = hexVal(input[i + 2]) orelse return try g_alloc.dupe(u8, input);
            try out.append(g_alloc, @intCast(h1 * 16 + h2));
            i += 3;
        } else if (input[i] == '+') {
            try out.append(g_alloc, ' ');
            i += 1;
        } else {
            try out.append(g_alloc, input[i]);
            i += 1;
        }
    }
    return out.items;
}
pub fn urlNoScheme(url: []const u8) []const u8 {
    return if (std.mem.indexOf(u8, url, "://")) |p| url[p + 3 ..] else url;
}
pub fn hostOf(url: []const u8) []const u8 {
    const no_scheme = urlNoScheme(url);
    var end = no_scheme.len;
    for (no_scheme, 0..) |c, i| {
        if (c == '/' or c == '?' or c == '#') {
            end = i;
            break;
        }
    }
    return no_scheme[0..end];
}
pub fn normKey(url: []const u8) ![]const u8 {
    var end = url.len;
    if (std.mem.indexOfScalar(u8, url, '#')) |i| end = i;
    var u = url[0..end];
    while (u.len > 0 and u[u.len - 1] == '/') u = u[0 .. u.len - 1];
    var out: List(u8) = .empty;
    var i: usize = 0;
    if (std.mem.indexOf(u8, u, "://")) |p| {
        try out.appendSlice(g_alloc, u[0 .. p + 3]);
        i = p + 3;
        if (startsWithCi(u[i..], "www.")) i += 4;
    }
    while (i < u.len) : (i += 1) try out.append(g_alloc, lower(u[i]));
    return out.items;
}

pub fn utf8Encode(cp: u32, out: *List(u8)) !void {
    var buf: [4]u8 = undefined;
    if (cp <= 0x10FFFF) {
        if (std.unicode.utf8Encode(@intCast(cp), &buf)) |n| {
            try out.appendSlice(g_alloc, buf[0..n]);
            return;
        } else |_| {}
    }
    try out.append(g_alloc, @intCast(0xE0 | (cp >> 12)));
    try out.append(g_alloc, @intCast(0x80 | ((cp >> 6) & 0x3F)));
    try out.append(g_alloc, @intCast(0x80 | (cp & 0x3F)));
}
pub fn appendCp(out: *List(u8), cp: u32) !void {
    if (cp == 0 or cp > 0x10FFFF) return;
    try utf8Encode(cp, out);
}
pub fn hexVal(c: u8) ?u32 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}
pub fn jsonStringAt(body: []const u8, start: usize) !struct { val: []const u8, end: usize } {
    var out: List(u8) = .empty;
    var i = start;
    while (i < body.len) {
        const c = body[i];
        if (c == '"') return .{ .val = out.items, .end = i + 1 };
        if (c == '\\' and i + 1 < body.len) {
            const e = body[i + 1];
            switch (e) {
                '"' => try out.append(g_alloc, '"'),
                '\\' => try out.append(g_alloc, '\\'),
                '/' => try out.append(g_alloc, '/'),
                'b' => try out.append(g_alloc, 8),
                'f' => try out.append(g_alloc, 12),
                'n' => try out.append(g_alloc, '\n'),
                'r' => try out.append(g_alloc, '\r'),
                't' => try out.append(g_alloc, '\t'),
                'u' => {
                    if (i + 5 < body.len) {
                        var cp: u32 = 0;
                        for (body[i + 2 ..][0..4]) |h| cp = cp * 16 + (hexVal(h) orelse 0);
                        i += 6;
                        if (cp >= 0xD800 and cp <= 0xDBFF and i + 5 < body.len and body[i] == '\\' and body[i + 1] == 'u') {
                            var lo: u32 = 0;
                            for (body[i + 2 ..][0..4]) |h| lo = lo * 16 + (hexVal(h) orelse 0);
                            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                                i += 6;
                            }
                        }
                        try utf8Encode(cp, &out);
                        continue;
                    }
                },
                else => try out.append(g_alloc, e),
            }
            i += 2;
            continue;
        }
        try out.append(g_alloc, c);
        i += 1;
    }
    return .{ .val = out.items, .end = i };
}
pub fn jsonField(body: []const u8, key: []const u8) ?[]const u8 {
    var pat_buf: [64]u8 = undefined;
    const pat = std.fmt.bufPrint(&pat_buf, "\"{s}\"", .{key}) catch return null;
    var pos: usize = 0;
    while (indexOfCi(body, pat, pos)) |m| {
        var i = m + pat.len;
        while (i < body.len and (body[i] == ':' or body[i] == ' ' or body[i] == '\t')) i += 1;
        if (i < body.len and body[i] == '"') {
            const r = jsonStringAt(body, i + 1) catch return null;
            return r.val;
        }
        pos = m + pat.len;
    }
    return null;
}

pub fn splitPath(url: []const u8) [][]const u8 {
    const no_scheme = urlNoScheme(url);
    const slash = std.mem.indexOfScalar(u8, no_scheme, '/') orelse return &.{};
    var segs: List([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, no_scheme[slash + 1 ..], '/');
    while (it.next()) |s| {
        const t = trim(s);
        if (t.len > 0) segs.append(g_alloc, t) catch break;
    }
    return segs.items;
}
