const std = @import("std");
const Alloc = std.mem.Allocator;
const List = std.ArrayList;

const BUILD_VERSION = "dev";
const UA = "qany/1.0 (+personal CLI search; keyless web)";
const ACCEPT = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8";

var g_alloc: Alloc = undefined;
var g_client: std.http.Client = undefined;
var g_marg_key: []const u8 = "";
var g_last_fetch_status: u32 = 0;
var g_marg_explicit: bool = false;

const Res = struct {
    title: []const u8,
    url: []const u8,
    snippet: []const u8,
    key: []const u8,
    score: f32 = 0,
};

fn lower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}
fn eqlCi(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
fn startsWithCi(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and eqlCi(s[0..prefix.len], prefix);
}
fn indexOfCi(hay: []const u8, needle: []const u8, start: usize) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    var i = start;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (eqlCi(hay[i..][0..needle.len], needle)) return i;
    }
    return null;
}
fn containsCi(hay: []const u8, needle: []const u8) bool {
    return indexOfCi(hay, needle, 0) != null;
}
fn lastIndexOf(hay: []const u8, needle: []const u8, before: usize) ?usize {
    const lim = @min(before, hay.len);
    if (lim < needle.len) return null;
    var i = lim - needle.len;
    while (true) {
        if (std.mem.eql(u8, hay[i..][0..needle.len], needle)) return i;
        if (i == 0) return null;
        i -= 1;
    }
}
fn trim(s: []const u8) []const u8 {
    var a: usize = 0;
    var b = s.len;
    while (a < b and std.ascii.isWhitespace(s[a])) a += 1;
    while (b > a and std.ascii.isWhitespace(s[b - 1])) b -= 1;
    return s[a..b];
}
fn isAlnum(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}
fn containsAnyCi(hay: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (containsCi(hay, p)) return true;
    }
    return false;
}
fn startsWithAnyCi(s: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (startsWithCi(s, p)) return true;
    }
    return false;
}
fn containsAny(hay: []const u8, list: []const []const u8) bool {
    for (list) |p| {
        if (std.mem.indexOf(u8, hay, p) != null) return true;
    }
    return false;
}
fn anyInList(terms: []const []const u8, list: []const []const u8) bool {
    for (terms) |t| {
        for (list) |w| {
            if (eqlCi(t, w)) return true;
        }
    }
    return false;
}
fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}
fn anyDigit(s: []const u8) bool {
    for (s) |c| {
        if (c >= '0' and c <= '9') return true;
    }
    return false;
}
const Tok = struct { tok: []const u8, start: usize };
fn nextTok(text: []const u8, pos: *usize) ?Tok {
    while (pos.* < text.len and !isAlnum(text[pos.*])) pos.* += 1;
    if (pos.* >= text.len) return null;
    const st = pos.*;
    while (pos.* < text.len and isAlnum(text[pos.*])) pos.* += 1;
    return .{ .tok = text[st..pos.*], .start = st };
}
fn verOrd(a: [3]u32, b: [3]u32) std.math.Order {
    for (0..3) |i| {
        if (a[i] != b[i]) return std.math.order(a[i], b[i]);
    }
    return .eq;
}
fn verMax(a: [3]u32, b: [3]u32) [3]u32 {
    return if (verOrd(a, b) == .lt) b else a;
}
fn collapseWs(s: []const u8) ![]const u8 {
    var toks: List([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
    while (it.next()) |t| try toks.append(g_alloc, t);
    return std.mem.join(g_alloc, " ", toks.items);
}
fn truncateWords(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    const cut = std.mem.lastIndexOfScalar(u8, s[0..max], ' ') orelse max;
    return s[0..cut];
}
fn percentEncode(input: []const u8, for_path: bool) ![]const u8 {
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
fn percentDecode(input: []const u8) ![]const u8 {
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
fn urlNoScheme(url: []const u8) []const u8 {
    return if (std.mem.indexOf(u8, url, "://")) |p| url[p + 3 ..] else url;
}
fn hostOf(url: []const u8) []const u8 {
    const no_scheme = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    var end = no_scheme.len;
    for (no_scheme, 0..) |c, i| {
        if (c == '/' or c == '?' or c == '#') {
            end = i;
            break;
        }
    }
    return no_scheme[0..end];
}
fn normKey(url: []const u8) ![]const u8 {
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

fn utf8Encode(cp: u32, out: *List(u8)) !void {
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
fn hexVal(c: u8) ?u32 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}
fn jsonStringAt(body: []const u8, start: usize) !struct { val: []const u8, end: usize } {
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
fn jsonField(body: []const u8, key: []const u8) ?[]const u8 {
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

const skip_tags = [_][]const u8{ "script", "style", "head", "nav", "header", "footer", "noscript", "svg", "form", "button", "iframe", "select", "dialog", "aside" };
const block_tags = [_][]const u8{ "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "main", "table", "ul", "ol", "blockquote", "pre", "figure", "figcaption", "br", "hr", "dt", "dd" };

fn inList(list: []const []const u8, name: []const u8) bool {
    for (list) |t| {
        if (eqlCi(t, name)) return true;
    }
    return false;
}
fn appendCp(out: *List(u8), cp: u32) !void {
    if (cp == 0 or cp > 0x10FFFF) return;
    try utf8Encode(cp, out);
}
fn namedEntity(ent: []const u8) ?[]const u8 {
    const table = [_][2][]const u8{
        .{ "ndash", "\u{2013}" },
        .{ "mdash", "\u{2014}" },
        .{ "hellip", "…" },
        .{ "lsquo", "‘" },
        .{ "rsquo", "’" },
        .{ "ldquo", "“" },
        .{ "rdquo", "”" },
        .{ "sbquo", "‚" },
        .{ "bdquo", "„" },
        .{ "dagger", "†" },
        .{ "Dagger", "‡" },
        .{ "permil", "‰" },
        .{ "prime", "′" },
        .{ "Prime", "″" },
        .{ "lsaquo", "‹" },
        .{ "rsaquo", "›" },
        .{ "copy", "©" },
        .{ "reg", "®" },
        .{ "trade", "™" },
        .{ "deg", "°" },
        .{ "middot", "·" },
        .{ "bull", "•" },
        .{ "laquo", "«" },
        .{ "raquo", "»" },
        .{ "times", "×" },
        .{ "divide", "÷" },
        .{ "plusmn", "±" },
        .{ "euro", "€" },
        .{ "pound", "£" },
        .{ "yen", "¥" },
        .{ "cent", "¢" },
        .{ "sect", "§" },
        .{ "para", "¶" },
        .{ "micro", "µ" },
        .{ "minus", "−" },
        .{ "lowast", "∗" },
        .{ "rarr", "→" },
        .{ "larr", "←" },
        .{ "uarr", "↑" },
        .{ "darr", "↓" },
        .{ "harr", "↔" },
        .{ "infin", "∞" },
        .{ "ne", "≠" },
        .{ "le", "≤" },
        .{ "ge", "≥" },
        .{ "asymp", "≈" },
        .{ "equiv", "≡" },
        .{ "sim", "∼" },
        .{ "cong", "≅" },
        .{ "prop", "∝" },
        .{ "sum", "∑" },
        .{ "prod", "∏" },
        .{ "radic", "√" },
        .{ "cap", "∩" },
        .{ "cup", "∪" },
        .{ "there4", "∴" },
        .{ "sub", "⊂" },
        .{ "sup", "⊃" },
        .{ "sube", "⊆" },
        .{ "supe", "⊇" },
        .{ "oplus", "⊕" },
        .{ "otimes", "⊗" },
        .{ "perp", "⊥" },
        .{ "sdot", "⋅" },
        .{ "alpha", "α" },
        .{ "beta", "β" },
        .{ "gamma", "γ" },
        .{ "delta", "δ" },
        .{ "epsilon", "ε" },
        .{ "theta", "θ" },
        .{ "lambda", "λ" },
        .{ "mu", "μ" },
        .{ "pi", "π" },
        .{ "sigma", "σ" },
        .{ "tau", "τ" },
        .{ "phi", "φ" },
        .{ "omega", "ω" },
        .{ "Alpha", "Α" },
        .{ "Beta", "Β" },
        .{ "Gamma", "Γ" },
        .{ "Delta", "Δ" },
        .{ "Theta", "Θ" },
        .{ "Lambda", "Λ" },
        .{ "Pi", "Π" },
        .{ "Sigma", "Σ" },
        .{ "Phi", "Φ" },
        .{ "Omega", "Ω" },
    };
    for (table) |e| {
        if (std.mem.eql(u8, ent, e[0])) return e[1];
    }
    return null;
}
fn htmlToText(html: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var i: usize = 0;
    var skipping = false;
    var skip_buf: [16]u8 = undefined;
    var skip_len: usize = 0;
    var skip_depth: usize = 0;
    var in_pre = false;
    while (i < html.len) {
        const c = html[i];
        if (c == '<') {
            if (std.mem.startsWith(u8, html[i..], "<!--")) {
                if (std.mem.indexOf(u8, html[i..], "-->")) |j| {
                    i += j + 3;
                    continue;
                }
                break;
            }
            var j = i + 1;
            if (j < html.len and html[j] == '!') {
                if (std.mem.indexOfScalar(u8, html[i..], '>')) |g| {
                    i += g + 1;
                    continue;
                }
                break;
            }
            var closing = false;
            if (j < html.len and html[j] == '/') {
                closing = true;
                j += 1;
            }
            const name_start = j;
            while (j < html.len and isAlnum(html[j])) j += 1;
            const name = html[name_start..j];
            const gt = blk: {
                var quote: u8 = 0;
                var scan = i + 1;
                while (scan < html.len) : (scan += 1) {
                    const sc = html[scan];
                    if (quote != 0) {
                        if (sc == quote) quote = 0;
                    } else if (sc == '"' or sc == '\'') {
                        quote = sc;
                    } else if (sc == '>') break;
                }
                if (scan >= html.len) break;
                break :blk scan - i;
            };
            const self_closing = gt >= 1 and html[i + gt - 1] == '/';
            if (eqlCi(name, "pre")) in_pre = !closing;
            if (skipping) {
                if (eqlCi(name, skip_buf[0..skip_len])) {
                    if (closing) {
                        skip_depth -= 1;
                        if (skip_depth == 0) skipping = false;
                    } else if (!self_closing) {
                        skip_depth += 1;
                    }
                }
            } else if (!closing and !self_closing and inList(&skip_tags, name)) {
                skipping = true;
                skip_depth = 1;
                skip_len = @min(name.len, skip_buf.len);
                for (name[0..skip_len], 0..) |ch, k| skip_buf[k] = lower(ch);
            } else if (!closing and !self_closing and containsAnyCi(html[i .. i + gt + 1], &.{ "p-lang", "interlanguage", "language-selector", "vector-toc", "id=\"toc\"", "infobox", "hatnote", "thumbcaption", "navbox", "sphinxsidebar", "sidebar ", "sidebar\"" })) {
                skipping = true;
                skip_depth = 1;
                skip_len = @min(name.len, skip_buf.len);
                for (name[0..skip_len], 0..) |ch, k| skip_buf[k] = lower(ch);
            } else if (inList(&block_tags, name)) {
                if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(g_alloc, '\n');
            }
            i += gt + 1;
            continue;
        }
        if (skipping) {
            i += 1;
            continue;
        }
        if (c == '&') {
            const semi = std.mem.indexOfScalar(u8, html[i..][0..@min(12, html.len - i)], ';');
            if (semi) |s| {
                const ent = html[i + 1 .. i + s];
                var handled = true;
                if (eqlCi(ent, "amp")) try out.append(g_alloc, '&') else if (eqlCi(ent, "lt")) try out.append(g_alloc, '<') else if (eqlCi(ent, "gt")) try out.append(g_alloc, '>') else if (eqlCi(ent, "quot")) try out.append(g_alloc, '"') else if (eqlCi(ent, "apos") or std.mem.eql(u8, ent, "#39")) try out.append(g_alloc, '\'') else if (eqlCi(ent, "nbsp")) try out.append(g_alloc, ' ') else if (namedEntity(ent)) |u| try out.appendSlice(g_alloc, u) else if (ent.len > 1 and ent[0] == '#') {
                    if (ent.len > 2 and (ent[1] == 'x' or ent[1] == 'X')) {
                        var cp: u32 = 0;
                        var bad = false;
                        for (ent[2..]) |h| {
                            if (hexVal(h)) |v| cp = cp * 16 + v else bad = true;
                        }
                        if (!bad) try appendCp(&out, cp) else handled = false;
                    } else {
                        const cp = std.fmt.parseInt(u32, ent[1..], 10) catch 0;
                        if (cp != 0) try appendCp(&out, cp) else handled = false;
                    }
                } else handled = false;
                if (handled) {
                    i += s + 1;
                    continue;
                }
            }
            try out.append(g_alloc, '&');
            i += 1;
            continue;
        }
        if (c == ' ' or c == '\t' or c == '\r') {
            if (in_pre) {
                try out.append(g_alloc, c);
                i += 1;
                continue;
            }
            if (out.items.len > 0 and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '\n') try out.append(g_alloc, ' ');
            i += 1;
            continue;
        }
        if (c == '\n') {
            if (in_pre) {
                if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(g_alloc, '\n');
            } else if (out.items.len > 0 and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '\n') {
                try out.append(g_alloc, ' ');
            }
            i += 1;
            continue;
        }
        try out.append(g_alloc, c);
        i += 1;
    }
    return out.items;
}
fn stripInline(html: []const u8) ![]const u8 {
    return (try collapseWs(try htmlToText(html)));
}
fn titleOf(html: []const u8) ![]const u8 {
    const t = indexOfCi(html, "<title", 0) orelse return "";
    const gt = std.mem.indexOfScalar(u8, html[t..], '>') orelse return "";
    const start = t + gt + 1;
    const end = indexOfCi(html, "</title>", start) orelse return "";
    return try stripInline(html[start..end]);
}
fn countOccurrences(hay: []const u8, needle: []const u8) usize {
    var n: usize = 0;
    var pos: usize = 0;
    while (indexOfCi(hay, needle, pos)) |m| {
        n += 1;
        pos = m + needle.len;
    }
    return n;
}
fn bodyToText(body: []const u8) ![]const u8 {
    var region = body;
    var is_wiki = false;
    if (indexOfCi(body, "id=\"mw-content-text\"", 0)) |m| {
        is_wiki = true;
        const start = (std.mem.indexOfScalar(u8, body[m..], '>') orelse 0) + m + 1;
        const end = indexOfCi(body, "printfooter", m) orelse @min(body.len, m + 800_000);
        region = body[start..end];
    } else if (indexOfCi(body, "role=\"main\"", 0)) |m| {
        const start = (std.mem.indexOfScalar(u8, body[m..], '>') orelse 0) + m + 1;
        const end = indexOfCi(body, "sphinxsidebar", m) orelse indexOfCi(body, "</body>", m) orelse @min(body.len, m + 500_000);
        region = body[start..end];
    } else if (indexOfCi(body, "<main", 0)) |m| {
        const end = indexOfCi(body, "</main>", m) orelse @min(body.len, m + 500_000);
        region = body[m..end];
    } else if (countOccurrences(body, "</article>") <= 2) {
        if (indexOfCi(body, "<article", 0)) |m| {
            const end = indexOfCi(body, "</article>", m) orelse @min(body.len, m + 500_000);
            region = body[m..end];
        }
    }
    const text = try htmlToText(region);
    return if (is_wiki) try stripCitations(text) else text;
}
fn stripCitations(text: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '[') {
            var j = i + 1;
            var any_digit = false;
            while (j < text.len and ((text[j] >= '0' and text[j] <= '9') or text[j] == ',' or text[j] == ' ')) {
                if (text[j] >= '0' and text[j] <= '9') any_digit = true;
                j += 1;
            }
            if (any_digit and j < text.len and text[j] == ']') {
                i = j + 1;
                continue;
            }
        }
        try out.append(g_alloc, text[i]);
        i += 1;
    }
    return out.items;
}

const Fetched = struct { status: std.http.Status, body: []const u8 };
fn statusOk(s: std.http.Status) bool {
    const c = @backingInt(s);
    return c >= 200 and c < 400;
}
fn get(url: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = ACCEPT }});
}
fn getAccept(url: []const u8, accept: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = accept }});
}
const FETCH_TIMEOUT_MS: u64 = 10_000;
var g_any_ok: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);
fn waitDone(done: *std.atomic.Value(bool)) bool {
    var waited: u64 = 0;
    while (waited < FETCH_TIMEOUT_MS) : (waited += 10) {
        if (done.load(.acquire)) return true;
        std.Io.sleep(g_client.io, .{ .nanoseconds = 10_000_000 }, .awake) catch {};
    }
    return done.load(.acquire);
}
const FetchSlot = struct {
    url: []const u8,
    extra: []const std.http.Header,
    result: ?Fetched = null,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};
fn fetchWorker(slot: *FetchSlot) void {
    slot.result = fetchDirect(slot.url, slot.extra) catch null;
    slot.done.store(true, .release);
}
fn fetchDirect(url: []const u8, extra: []const std.http.Header) !Fetched {
    var aw = std.Io.Writer.Allocating.init(g_alloc);
    const r = try g_client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
        .headers = .{ .user_agent = .{ .override = UA } },
        .extra_headers = extra,
    });
    return .{ .status = r.status, .body = aw.written() };
}
fn fetchH(url: []const u8, extra: []const std.http.Header) !Fetched {
    const slot = g_alloc.create(FetchSlot) catch return fetchDirect(url, extra);
    slot.* = .{ .url = url, .extra = extra };
    if (std.Thread.spawn(.{}, fetchWorker, .{slot})) |th| {
        th.detach();
    } else |_| {
        return fetchDirect(url, extra);
    }
    if (waitDone(&slot.done)) {
        if (slot.result) |r| {
            if (statusOk(r.status)) g_any_ok.store(true, .release);
            return r;
        }
    }
    return error.Timeout;
}
const RedirSlot = struct {
    url: []const u8,
    result: ?[]const u8 = null,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};
fn redirWorker(slot: *RedirSlot) void {
    slot.result = resolveRedirectDirect(slot.url);
    slot.done.store(true, .release);
}
fn resolveRedirectDirect(url: []const u8) ?[]const u8 {
    const uri = std.Uri.parse(url) catch return null;
    var req = g_client.request(.GET, uri, .{
        .redirect_behavior = .unhandled,
        .headers = .{ .user_agent = .{ .override = UA } },
    }) catch return null;
    defer req.deinit();
    req.sendBodiless() catch return null;
    var buf: [8192]u8 = undefined;
    const res = req.receiveHead(&buf) catch return null;
    const loc = res.head.location orelse return null;
    return g_alloc.dupe(u8, loc) catch return null;
}
fn resolveRedirect(url: []const u8) ?[]const u8 {
    const slot = g_alloc.create(RedirSlot) catch return resolveRedirectDirect(url);
    slot.* = .{ .url = url };
    if (std.Thread.spawn(.{}, redirWorker, .{slot})) |th| {
        th.detach();
    } else |_| {
        return resolveRedirectDirect(url);
    }
    if (waitDone(&slot.done)) return slot.result;
    return null;
}

const PdfStream = struct { obj: u32, dict: []const u8, data: ?[]const u8 };
const CmapKey = struct { cmap: u32, code: u64, len: u8 };
const CmapInfo = struct { code_len: u8 = 1, max_len: u8 = 1, has_codespace: bool = false };
const TJItem = union(enum) { str: []const u8, num: f32 };
const CmapTok = union(enum) { hex: []const u8, lit: []const u8, arr: []const CmapTok };
const winansi_high = [_]u32{ 0x20AC, 0, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0, 0x17D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0, 0x17E, 0x178 };

fn isPdfWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == 0 or c == 12;
}
fn isPdfDelim(c: u8) bool {
    return isPdfWs(c) or c == '(' or c == ')' or c == '<' or c == '>' or c == '[' or c == ']' or c == '{' or c == '}' or c == '/' or c == '%';
}
fn pdfPackCode(bytes: []const u8) u64 {
    var v: u64 = 0;
    for (bytes) |b| v = (v << 8) | b;
    return v;
}
fn pdfParseUint(s: []const u8, start: usize) ?struct { v: u64, end: usize } {
    var i = start;
    while (i < s.len and isPdfWs(s[i])) i += 1;
    const ds = i;
    var v: u64 = 0;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
        v = v * 10 + (s[i] - '0');
        if (v > 0xFFFFFFFF) return null;
    }
    if (i == ds) return null;
    return .{ .v = v, .end = i };
}
fn pdfDictInt(dict: []const u8, key: []const u8) ?u64 {
    const p = std.mem.indexOf(u8, dict, key) orelse return null;
    const r = pdfParseUint(dict, p + key.len) orelse return null;
    return r.v;
}
fn pdfInflate(raw: []const u8, win: []u8) ?[]const u8 {
    var fr = std.Io.Reader.fixed(raw);
    var dec = std.compress.flate.Decompress.init(&fr, .zlib, win);
    var out: List(u8) = .empty;
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = dec.reader.readSliceShort(&buf) catch {
            return if (out.items.len > 0) out.items else null;
        };
        if (n == 0) break;
        out.appendSlice(g_alloc, buf[0..n]) catch return null;
        if (out.items.len > 16_000_000) return null;
    }
    return out.items;
}
fn pdfHexToBytes(hex: []const u8, out: *List(u8)) void {
    var hi: ?u32 = null;
    for (hex) |c| {
        const v = hexVal(c) orelse continue;
        if (hi) |h| {
            out.append(g_alloc, @intCast(h * 16 + v)) catch {};
            hi = null;
        } else hi = v;
    }
    if (hi) |h| out.append(g_alloc, @intCast(h << 4)) catch {};
}
fn pdfLiteralBytes(s: []const u8, start: usize) struct { bytes: []const u8, end: usize } {
    var out: List(u8) = .empty;
    var depth: usize = 1;
    var i = start + 1;
    while (i < s.len and depth > 0) {
        const c = s[i];
        if (c == '\\') {
            i += 1;
            if (i >= s.len) break;
            const e = s[i];
            switch (e) {
                'n' => out.append(g_alloc, '\n') catch {},
                'r' => out.append(g_alloc, '\r') catch {},
                't' => out.append(g_alloc, '\t') catch {},
                'b' => out.append(g_alloc, 8) catch {},
                'f' => out.append(g_alloc, 12) catch {},
                '(', ')', '\\' => out.append(g_alloc, e) catch {},
                '0'...'7' => {
                    var v: u32 = e - '0';
                    var cnt: usize = 1;
                    while (cnt < 3 and i + 1 < s.len and s[i + 1] >= '0' and s[i + 1] <= '7') {
                        i += 1;
                        v = v * 8 + (s[i] - '0');
                        cnt += 1;
                    }
                    out.append(g_alloc, @intCast(v & 0xFF)) catch {};
                },
                '\n' => {},
                '\r' => {
                    if (i + 1 < s.len and s[i + 1] == '\n') i += 1;
                },
                else => out.append(g_alloc, e) catch {},
            }
            i += 1;
            continue;
        }
        if (c == '(') {
            depth += 1;
        } else if (c == ')') {
            depth -= 1;
            if (depth == 0) {
                i += 1;
                break;
            }
        }
        out.append(g_alloc, c) catch {};
        i += 1;
    }
    return .{ .bytes = out.items, .end = i };
}
fn pdfUtf16ToUtf8(bytes: []const u8, out: *List(u8)) void {
    if (bytes.len == 1) {
        appendCp(out, bytes[0]) catch {};
        return;
    }
    var i: usize = 0;
    if (bytes.len >= 2 and bytes[0] == 0xFE and bytes[1] == 0xFF) i = 2;
    while (i + 1 < bytes.len) {
        var cp: u32 = (@as(u32, bytes[i]) << 8) | bytes[i + 1];
        i += 2;
        if (cp >= 0xD800 and cp <= 0xDBFF and i + 1 < bytes.len) {
            const lo: u32 = (@as(u32, bytes[i]) << 8) | bytes[i + 1];
            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                i += 2;
            }
        }
        appendCp(out, cp) catch {};
    }
    if (i < bytes.len) appendCp(out, bytes[i]) catch {};
}
fn pdfDstText(tok: CmapTok, out: *List(u8)) void {
    switch (tok) {
        .hex => |b| pdfUtf16ToUtf8(b, out),
        .lit => |b| {
            if (b.len >= 2 and b[0] == 0xFE and b[1] == 0xFF) {
                pdfUtf16ToUtf8(b, out);
            } else {
                for (b) |c| appendCp(out, c) catch {};
            }
        },
        .arr => |items| {
            for (items) |it| pdfDstText(it, out);
        },
    }
}
fn pdfTokenizeCmap(s: []const u8) List(CmapTok) {
    var out: List(CmapTok) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (isPdfWs(c)) {
            i += 1;
            continue;
        }
        if (c == '%') {
            while (i < s.len and s[i] != '\n') i += 1;
            continue;
        }
        if (c == '<') {
            if (i + 1 < s.len and s[i + 1] == '<') {
                i += 2;
                continue;
            }
            const j = std.mem.indexOfScalar(u8, s[i..], '>') orelse break;
            var bs: List(u8) = .empty;
            pdfHexToBytes(s[i + 1 .. i + j], &bs);
            out.append(g_alloc, .{ .hex = bs.items }) catch {};
            i += j + 1;
            continue;
        }
        if (c == '>') {
            i += 1;
            continue;
        }
        if (c == '(') {
            const r = pdfLiteralBytes(s, i);
            out.append(g_alloc, .{ .lit = r.bytes }) catch {};
            i = r.end;
            continue;
        }
        if (c == '[') {
            var items: List(CmapTok) = .empty;
            i += 1;
            while (i < s.len and s[i] != ']') {
                if (isPdfWs(s[i])) {
                    i += 1;
                } else if (s[i] == '<' and i + 1 < s.len and s[i + 1] != '<') {
                    const j = std.mem.indexOfScalar(u8, s[i..], '>') orelse break;
                    var bs: List(u8) = .empty;
                    pdfHexToBytes(s[i + 1 .. i + j], &bs);
                    items.append(g_alloc, .{ .hex = bs.items }) catch {};
                    i += j + 1;
                } else if (s[i] == '(') {
                    const r = pdfLiteralBytes(s, i);
                    items.append(g_alloc, .{ .lit = r.bytes }) catch {};
                    i = r.end;
                } else {
                    i += 1;
                }
            }
            if (i < s.len) i += 1;
            out.append(g_alloc, .{ .arr = items.items }) catch {};
            continue;
        }
        while (i < s.len and !isPdfDelim(s[i])) i += 1;
        if (i < s.len and isPdfDelim(s[i]) and !isPdfWs(s[i]) and s[i] != '/') i += 1;
    }
    return out;
}
fn pdfSrcBytes(tok: CmapTok) ?[]const u8 {
    return switch (tok) {
        .hex => |b| b,
        .lit => |b| b,
        .arr => null,
    };
}
const FontWidths = struct { first: u32, vals: []const f32 };
const PdfFonts = struct {
    font_cmap: std.StringHashMap(u32),
    entries: std.AutoHashMap(CmapKey, []const u8),
    infos: std.AutoHashMap(u32, CmapInfo),
    widths: std.StringHashMap(FontWidths),
    fn decode(self: *PdfFonts, bytes: []const u8, font: ?[]const u8, out: *List(u8), font_size: f32) ?f32 {
        if (font) |fnm| {
            if (self.font_cmap.get(fnm)) |cmap| {
                if (self.infos.get(cmap)) |info| {
                    var adv: f32 = 0;
                    var adv_ok = font_size > 0;
                    const fw = self.widths.get(fnm);
                    if (fw == null) adv_ok = false;
                    var i: usize = 0;
                    while (i < bytes.len) {
                        var matched = false;
                        var len_try: usize = info.max_len;
                        while (len_try >= 1) : (len_try -= 1) {
                            if (i + len_try <= bytes.len) {
                                const code = pdfPackCode(bytes[i..][0..len_try]);
                                const key = CmapKey{ .cmap = cmap, .code = code, .len = @intCast(len_try) };
                                if (self.entries.get(key)) |txt| {
                                    out.appendSlice(g_alloc, txt) catch {};
                                    if (adv_ok) {
                                        if (fw) |w| {
                                            if (code >= w.first and code - w.first < w.vals.len) {
                                                adv += w.vals[@intCast(code - w.first)] * font_size / 1000;
                                            } else adv_ok = false;
                                        }
                                    }
                                    i += len_try;
                                    matched = true;
                                    break;
                                }
                            }
                            if (len_try == 1) break;
                        }
                        if (!matched) {
                            adv_ok = false;
                            const skipn: usize = @max(1, @min(@as(usize, info.code_len), bytes.len - i));
                            i += skipn;
                        }
                    }
                    return if (adv_ok) adv else null;
                }
            }
        }
        if (bytes.len >= 2 and bytes[0] == 0xFE and bytes[1] == 0xFF) {
            pdfUtf16ToUtf8(bytes, out);
            return null;
        }
        if (bytes.len >= 4 and bytes.len % 2 == 0) {
            var all_zero_hi = true;
            var k: usize = 0;
            while (k < bytes.len) : (k += 2) {
                if (bytes[k] != 0) all_zero_hi = false;
            }
            if (all_zero_hi) {
                pdfUtf16ToUtf8(bytes, out);
                return null;
            }
        }
        var adv: f32 = 0;
        var adv_ok = font_size > 0;
        if (font) |fnm| {
            if (self.widths.get(fnm)) |w| {
                for (bytes) |b| {
                    if (b >= w.first and b - w.first < w.vals.len) {
                        adv += w.vals[b - w.first] * font_size / 1000;
                    } else adv_ok = false;
                }
            } else adv_ok = false;
        } else adv_ok = false;
        for (bytes) |b| {
            if (b == 0) continue;
            if (b == '\n' or b == '\r' or b == '\t') {
                out.append(g_alloc, ' ') catch {};
            } else if (b < 0x20) {
                continue;
            } else if (b >= 0x80 and b < 0xA0) {
                const cp = winansi_high[b - 0x80];
                if (cp != 0) appendCp(out, cp) catch {};
            } else {
                appendCp(out, b) catch {};
            }
        }
        return if (adv_ok) adv else null;
    }
};
const PdfSink = struct {
    out: List(u8) = .empty,
    cur_x: f32 = 0,
    cur_y: f32 = 0,
    last_y: f32 = 0,
    last_frag_x: f32 = 0,
    last_advance: ?f32 = null,
    has_last: bool = false,
    pending: bool = false,
    fn emit(self: *PdfSink, scratch: *List(u8), advance: ?f32, font_size: f32) void {
        if (scratch.items.len == 0) return;
        if (self.pending and self.has_last and self.out.items.len > 0) {
            const lastc = self.out.items[self.out.items.len - 1];
            if (@abs(self.cur_y - self.last_y) > 0.5) {
                if (lastc != '\n') self.out.append(g_alloc, '\n') catch {};
            } else if (font_size > 0 and lastc != ' ' and lastc != '\n') {
                if (self.last_advance) |la| {
                    const gap = self.cur_x - (self.last_frag_x + la);
                    if (gap > 0.3 * font_size) self.out.append(g_alloc, ' ') catch {};
                }
            }
        }
        self.out.appendSlice(g_alloc, scratch.items) catch {};
        if (!self.pending and self.has_last) {
            if (self.last_advance) |la| {
                self.last_frag_x += la;
            } else {
                self.last_frag_x = self.cur_x;
            }
        } else {
            self.last_frag_x = self.cur_x;
        }
        self.last_advance = advance;
        self.last_y = self.cur_y;
        self.has_last = true;
        self.pending = false;
    }
};
fn pdfFontWidths(body: []const u8, objects: *std.AutoHashMap(u32, []const u8)) ?FontWidths {
    const wp = std.mem.indexOf(u8, body, "/Widths") orelse return null;
    var i = wp + "/Widths".len;
    while (i < body.len and isPdfWs(body[i])) i += 1;
    var arr_body = body;
    var arr_start: usize = 0;
    if (i < body.len and body[i] >= '0' and body[i] <= '9') {
        const on = pdfRefObjNum(body, i) orelse return null;
        arr_body = objects.get(on) orelse return null;
    } else {
        arr_start = i;
    }
    const lb = std.mem.indexOfScalar(u8, arr_body[arr_start..], '[') orelse return null;
    var vals: List(f32) = .empty;
    var j = arr_start + lb + 1;
    while (j < arr_body.len and arr_body[j] != ']') {
        if (isPdfWs(arr_body[j])) {
            j += 1;
            continue;
        }
        var k = j;
        while (k < arr_body.len and !isPdfDelim(arr_body[k])) k += 1;
        if (k == j) {
            j += 1;
            continue;
        }
        if (std.fmt.parseFloat(f32, arr_body[j..k]) catch null) |fv| vals.append(g_alloc, fv) catch {};
        j = k;
    }
    if (vals.items.len == 0) return null;
    const first_v = pdfDictInt(body, "/FirstChar") orelse 0;
    return .{ .first = @intCast(first_v), .vals = vals.items };
}
fn pdfRefObjNum(s: []const u8, start: usize) ?u32 {
    const a = pdfParseUint(s, start) orelse return null;
    const b = pdfParseUint(s, a.end) orelse return null;
    var i = b.end;
    while (i < s.len and isPdfWs(s[i])) i += 1;
    if (i >= s.len or s[i] != 'R') return null;
    return @intCast(a.v);
}
fn pdfToUnicodeRef(body: []const u8, objects: *std.AutoHashMap(u32, []const u8)) ?u32 {
    if (std.mem.indexOf(u8, body, "/ToUnicode")) |p| {
        if (pdfRefObjNum(body, p + "/ToUnicode".len)) |n| return n;
    }
    if (std.mem.indexOf(u8, body, "/DescendantFonts")) |p| {
        var i = p + "/DescendantFonts".len;
        while (i < body.len and isPdfWs(body[i])) i += 1;
        if (i < body.len and body[i] == '[') {
            if (pdfRefObjNum(body, i + 1)) |dn| {
                if (objects.get(dn)) |db| {
                    if (std.mem.indexOf(u8, db, "/ToUnicode")) |q| {
                        if (pdfRefObjNum(db, q + "/ToUnicode".len)) |n| return n;
                    }
                }
            }
        }
    }
    return null;
}
fn pdfToText(body: []const u8) ?[]const u8 {
    var objects = std.AutoHashMap(u32, []const u8).init(g_alloc);
    var bodies: List([]const u8) = .empty;
    var streams: List(PdfStream) = .empty;
    const win = g_alloc.alloc(u8, 65536) catch return null;
    var pos: usize = 0;
    while (pos < body.len) {
        const rel = std.mem.indexOf(u8, body[pos..], "obj") orelse break;
        const obj_at = pos + rel;
        if (obj_at + 3 >= body.len or !(isPdfWs(body[obj_at + 3]) or body[obj_at + 3] == '<' or body[obj_at + 3] == '/' or body[obj_at + 3] == '%')) {
            pos = obj_at + 3;
            continue;
        }
        var e = obj_at;
        while (e > 0 and isPdfWs(body[e - 1])) e -= 1;
        const gen_end = e;
        while (e > 0 and body[e - 1] >= '0' and body[e - 1] <= '9') e -= 1;
        if (e == gen_end) {
            pos = obj_at + 3;
            continue;
        }
        while (e > 0 and isPdfWs(body[e - 1])) e -= 1;
        const num_end = e;
        while (e > 0 and body[e - 1] >= '0' and body[e - 1] <= '9') e -= 1;
        if (e == num_end) {
            pos = obj_at + 3;
            continue;
        }
        if (e > 0 and !isPdfWs(body[e - 1]) and body[e - 1] != '>') {
            pos = obj_at + 3;
            continue;
        }
        const num: u32 = @intCast(std.fmt.parseInt(u64, body[e..num_end], 10) catch {
            pos = obj_at + 3;
            continue;
        });
        const bstart = obj_at + 3;
        const endobj_rel = std.mem.indexOf(u8, body[bstart..], "endobj");
        const limit = if (endobj_rel) |r| bstart + r else body.len;
        var stream_at: ?usize = null;
        var scan = bstart;
        while (std.mem.indexOf(u8, body[scan..limit], "stream")) |sr| {
            const sp = scan + sr;
            const after = sp + 6;
            if (after < body.len and (body[after] == '\n' or body[after] == '\r') and !(sp >= 3 and std.mem.eql(u8, body[sp - 3 .. sp], "end"))) {
                stream_at = sp;
                break;
            }
            scan = sp + 6;
        }
        if (stream_at) |sp| {
            var raw_start = sp + 6;
            if (raw_start + 1 < body.len and body[raw_start] == '\r' and body[raw_start + 1] == '\n') {
                raw_start += 2;
            } else {
                raw_start += 1;
            }
            const endstream_rel = std.mem.indexOf(u8, body[raw_start..], "endstream") orelse {
                pos = sp + 6;
                continue;
            };
            const es_abs = raw_start + endstream_rel;
            var raw_end = es_abs;
            if (raw_end >= raw_start + 2 and std.mem.eql(u8, body[raw_end - 2 .. raw_end], "\r\n")) {
                raw_end -= 2;
            } else if (raw_end > raw_start and (body[raw_end - 1] == '\n' or body[raw_end - 1] == '\r')) {
                raw_end -= 1;
            }
            const dict = body[bstart..sp];
            if (pdfDictInt(dict, "/Length")) |lv| {
                var is_ref = false;
                if (std.mem.indexOf(u8, dict, "/Length")) |lp| {
                    const a = pdfParseUint(dict, lp + "/Length".len);
                    if (a) |av| {
                        if (pdfRefObjNum(dict, lp + "/Length".len) != null) is_ref = true;
                        _ = av;
                    }
                }
                if (!is_ref and lv > 0 and raw_start + lv <= es_abs) raw_end = raw_start + @as(usize, @intCast(lv));
            }
            var data: ?[]const u8 = null;
            if (std.mem.indexOf(u8, dict, "FlateDecode") != null) {
                data = pdfInflate(body[raw_start..raw_end], win);
            } else if (std.mem.indexOf(u8, dict, "/Filter") == null) {
                data = body[raw_start..raw_end];
            }
            streams.append(g_alloc, .{ .obj = num, .dict = dict, .data = data }) catch {};
            objects.put(num, dict) catch {};
            bodies.append(g_alloc, dict) catch {};
            if (data) |dec| {
                if (std.mem.indexOf(u8, dict, "ObjStm") != null) {
                    if (pdfDictInt(dict, "/First")) |fv| {
                        const first: usize = @intCast(fv);
                        if (first <= dec.len) {
                            var hdr_nums: List(u64) = .empty;
                            var hi: usize = 0;
                            while (hi < first) {
                                if (dec[hi] >= '0' and dec[hi] <= '9') {
                                    var v: u64 = 0;
                                    while (hi < first and dec[hi] >= '0' and dec[hi] <= '9') : (hi += 1) v = v * 10 + (dec[hi] - '0');
                                    hdr_nums.append(g_alloc, v) catch {};
                                } else hi += 1;
                            }
                            var pi: usize = 0;
                            while (pi + 1 < hdr_nums.items.len) : (pi += 2) {
                                const onum: u32 = @intCast(hdr_nums.items[pi]);
                                const off: usize = @intCast(hdr_nums.items[pi + 1]);
                                const s0 = first + off;
                                const e0 = if (pi + 3 < hdr_nums.items.len) first + @as(usize, @intCast(hdr_nums.items[pi + 3])) else dec.len;
                                if (s0 < dec.len and e0 <= dec.len and s0 < e0 and !objects.contains(onum)) {
                                    objects.put(onum, dec[s0..e0]) catch {};
                                    bodies.append(g_alloc, dec[s0..e0]) catch {};
                                }
                            }
                        }
                    }
                }
            }
            pos = es_abs + 9;
        } else if (endobj_rel) |r| {
            const eend = bstart + r;
            objects.put(num, body[bstart..eend]) catch {};
            bodies.append(g_alloc, body[bstart..eend]) catch {};
            pos = eend + 6;
        } else break;
    }
    if (streams.items.len == 0) return null;
    var fonts = PdfFonts{
        .font_cmap = std.StringHashMap(u32).init(g_alloc),
        .entries = std.AutoHashMap(CmapKey, []const u8).init(g_alloc),
        .infos = std.AutoHashMap(u32, CmapInfo).init(g_alloc),
        .widths = std.StringHashMap(FontWidths).init(g_alloc),
    };
    for (streams.items) |st| {
        const dec = st.data orelse continue;
        const has_bfchar = std.mem.indexOf(u8, dec, "beginbfchar") != null;
        const has_bfrange = std.mem.indexOf(u8, dec, "beginbfrange") != null;
        if (!has_bfchar and !has_bfrange) continue;
        var info = CmapInfo{};
        if (std.mem.indexOf(u8, dec, "begincodespacerange")) |cs| {
            const ce = std.mem.indexOf(u8, dec[cs..], "endcodespacerange") orelse dec.len;
            for (pdfTokenizeCmap(dec[cs..][0..ce]).items) |tok| {
                if (tok == .hex and tok.hex.len > 0) {
                    info.code_len = @intCast(@min(@as(usize, 8), tok.hex.len));
                    info.has_codespace = true;
                    break;
                }
            }
        }
        if (has_bfchar) {
            if (std.mem.indexOf(u8, dec, "beginbfchar")) |bs| {
                const be = std.mem.indexOf(u8, dec[bs..], "endbfchar") orelse dec.len;
                const toks = pdfTokenizeCmap(dec[bs..][0..be]);
                var ti: usize = 0;
                while (ti + 1 < toks.items.len) : (ti += 2) {
                    const src = pdfSrcBytes(toks.items[ti]) orelse continue;
                    if (src.len == 0 or src.len > 8) continue;
                    var txt: List(u8) = .empty;
                    pdfDstText(toks.items[ti + 1], &txt);
                    fonts.entries.put(.{ .cmap = st.obj, .code = pdfPackCode(src), .len = @intCast(src.len) }, txt.items) catch {};
                    if (src.len > info.max_len) info.max_len = @intCast(src.len);
                }
            }
        }
        if (has_bfrange) {
            if (std.mem.indexOf(u8, dec, "beginbfrange")) |bs| {
                const be = std.mem.indexOf(u8, dec[bs..], "endbfrange") orelse dec.len;
                const toks = pdfTokenizeCmap(dec[bs..][0..be]);
                var ti: usize = 0;
                while (ti + 2 < toks.items.len) : (ti += 3) {
                    const lo_b = pdfSrcBytes(toks.items[ti]) orelse continue;
                    const hi_b = pdfSrcBytes(toks.items[ti + 1]) orelse continue;
                    if (lo_b.len == 0 or lo_b.len > 8 or hi_b.len != lo_b.len) continue;
                    const lo_v = pdfPackCode(lo_b);
                    const hi_v = pdfPackCode(hi_b);
                    if (hi_v < lo_v or hi_v - lo_v > 8192) continue;
                    switch (toks.items[ti + 2]) {
                        .arr => |items| {
                            for (items, 0..) |it_tok, idx| {
                                const code_v = lo_v + idx;
                                if (code_v > hi_v) break;
                                var txt: List(u8) = .empty;
                                pdfDstText(it_tok, &txt);
                                fonts.entries.put(.{ .cmap = st.obj, .code = code_v, .len = @intCast(lo_b.len) }, txt.items) catch {};
                            }
                        },
                        .hex => |dst_b| {
                            var code_v = lo_v;
                            while (code_v <= hi_v) : (code_v += 1) {
                                var txt: List(u8) = .empty;
                                if (dst_b.len <= 2) {
                                    var cp: u32 = 0;
                                    for (dst_b) |b| cp = (cp << 8) | b;
                                    appendCp(&txt, cp + @as(u32, @intCast(code_v - lo_v))) catch {};
                                } else {
                                    var tmp: List(u8) = .empty;
                                    tmp.appendSlice(g_alloc, dst_b) catch {};
                                    if (tmp.items.len >= 2) {
                                        const last: u64 = ((@as(u64, tmp.items[tmp.items.len - 2]) << 8) | tmp.items[tmp.items.len - 1]) + (code_v - lo_v);
                                        tmp.items[tmp.items.len - 2] = @intCast((last >> 8) & 0xFF);
                                        tmp.items[tmp.items.len - 1] = @intCast(last & 0xFF);
                                    }
                                    pdfUtf16ToUtf8(tmp.items, &txt);
                                }
                                fonts.entries.put(.{ .cmap = st.obj, .code = code_v, .len = @intCast(lo_b.len) }, txt.items) catch {};
                            }
                        },
                        .lit => |dst_b| {
                            var txt: List(u8) = .empty;
                            pdfDstText(toks.items[ti + 2], &txt);
                            _ = dst_b;
                            var code_v = lo_v;
                            while (code_v <= hi_v) : (code_v += 1) {
                                fonts.entries.put(.{ .cmap = st.obj, .code = code_v, .len = @intCast(lo_b.len) }, txt.items) catch {};
                            }
                        },
                    }
                    if (lo_b.len > info.max_len) info.max_len = @intCast(lo_b.len);
                }
            }
        }
        if (!info.has_codespace) info.code_len = @max(1, info.max_len);
        fonts.infos.put(st.obj, info) catch {};
    }
    for (bodies.items) |bd| {
        var i: usize = 0;
        while (std.mem.indexOfScalar(u8, bd[i..], '/')) |sr| {
            var j = i + sr + 1;
            const ns = j;
            while (j < bd.len and !isPdfDelim(bd[j])) j += 1;
            if (j == ns) {
                i = ns;
                continue;
            }
            const name = bd[ns..j];
            var k = j;
            while (k < bd.len and isPdfWs(bd[k])) k += 1;
            if (k < bd.len and bd[k] >= '0' and bd[k] <= '9') {
                if (pdfRefObjNum(bd, k)) |tn| {
                    if (objects.get(tn)) |tb| {
                        if (pdfToUnicodeRef(tb, &objects)) |tu| fonts.font_cmap.put(name, tu) catch {};
                        if (pdfFontWidths(tb, &objects)) |w| fonts.widths.put(name, w) catch {};
                    }
                }
            } else if (k + 1 < bd.len and bd[k] == '<' and bd[k + 1] == '<') {
                var depth: usize = 0;
                var m = k;
                var slice_end = bd.len;
                while (m + 1 < bd.len) {
                    if (bd[m] == '<' and bd[m + 1] == '<') {
                        depth += 1;
                        m += 2;
                    } else if (bd[m] == '>' and bd[m + 1] == '>') {
                        depth -= 1;
                        m += 2;
                        if (depth == 0) {
                            slice_end = m;
                            break;
                        }
                    } else m += 1;
                }
                if (pdfToUnicodeRef(bd[k..slice_end], &objects)) |tu| fonts.font_cmap.put(name, tu) catch {};
                if (pdfFontWidths(bd[k..slice_end], &objects)) |w| fonts.widths.put(name, w) catch {};
            }
            i = j;
        }
    }
    var sink = PdfSink{};
    var scratch: List(u8) = .empty;
    var font: ?[]const u8 = null;
    var font_size: f32 = 0;
    var nums: List(f32) = .empty;
    var arr: List(TJItem) = .empty;
    var has_arr = false;
    var last_str: ?[]const u8 = null;
    var last_name: ?[]const u8 = null;
    for (streams.items) |st| {
        const dec = st.data orelse continue;
        if (std.mem.indexOf(u8, dec, "begincmap") != null or std.mem.indexOf(u8, dec, "beginbfchar") != null) continue;
        if (std.mem.indexOf(u8, st.dict, "ObjStm") != null or std.mem.indexOf(u8, st.dict, "FontFile") != null or std.mem.indexOf(u8, st.dict, "/XRef") != null or std.mem.indexOf(u8, st.dict, "/Image") != null) continue;
        var i: usize = 0;
        while (i < dec.len) {
            const c = dec[i];
            if (isPdfWs(c)) {
                i += 1;
                continue;
            }
            if (c == '%') {
                while (i < dec.len and dec[i] != '\n') i += 1;
                continue;
            }
            if (c == '(') {
                const r = pdfLiteralBytes(dec, i);
                last_str = r.bytes;
                has_arr = false;
                i = r.end;
                continue;
            }
            if (c == '<') {
                if (i + 1 < dec.len and dec[i + 1] == '<') {
                    var depth: usize = 0;
                    while (i + 1 < dec.len) {
                        if (dec[i] == '<' and dec[i + 1] == '<') {
                            depth += 1;
                            i += 2;
                        } else if (dec[i] == '>' and dec[i + 1] == '>') {
                            depth -= 1;
                            i += 2;
                            if (depth == 0) break;
                        } else i += 1;
                    }
                    last_str = null;
                    continue;
                }
                const j = std.mem.indexOfScalar(u8, dec[i..], '>') orelse break;
                var bs: List(u8) = .empty;
                pdfHexToBytes(dec[i + 1 .. i + j], &bs);
                last_str = bs.items;
                has_arr = false;
                i += j + 1;
                continue;
            }
            if (c == '[') {
                arr.clearRetainingCapacity();
                has_arr = true;
                last_str = null;
                i += 1;
                while (i < dec.len and dec[i] != ']') {
                    if (isPdfWs(dec[i])) {
                        i += 1;
                    } else if (dec[i] == '(') {
                        const r = pdfLiteralBytes(dec, i);
                        arr.append(g_alloc, .{ .str = r.bytes }) catch {};
                        i = r.end;
                    } else if (dec[i] == '<' and i + 1 < dec.len and dec[i + 1] != '<') {
                        const j = std.mem.indexOfScalar(u8, dec[i..], '>') orelse break;
                        var bs: List(u8) = .empty;
                        pdfHexToBytes(dec[i + 1 .. i + j], &bs);
                        arr.append(g_alloc, .{ .str = bs.items }) catch {};
                        i += j + 1;
                    } else if ((dec[i] >= '0' and dec[i] <= '9') or dec[i] == '-' or dec[i] == '+' or dec[i] == '.') {
                        var j = i;
                        while (j < dec.len and !isPdfDelim(dec[j])) j += 1;
                        if (std.fmt.parseFloat(f32, dec[i..j]) catch null) |fv| arr.append(g_alloc, .{ .num = fv }) catch {};
                        i = j;
                    } else i += 1;
                }
                if (i < dec.len) i += 1;
                continue;
            }
            if (c == ']') {
                i += 1;
                continue;
            }
            if (c == '/') {
                var j = i + 1;
                while (j < dec.len and !isPdfDelim(dec[j])) j += 1;
                last_name = dec[i + 1 .. j];
                i = j;
                continue;
            }
            if ((c >= '0' and c <= '9') or ((c == '-' or c == '+') and i + 1 < dec.len and ((dec[i + 1] >= '0' and dec[i + 1] <= '9') or dec[i + 1] == '.')) or (c == '.' and i + 1 < dec.len and dec[i + 1] >= '0' and dec[i + 1] <= '9')) {
                var j = i;
                while (j < dec.len and !isPdfDelim(dec[j])) j += 1;
                if (std.fmt.parseFloat(f32, dec[i..j]) catch null) |fv| nums.append(g_alloc, fv) catch {};
                i = j;
                continue;
            }
            var j = i;
            while (j < dec.len and !isPdfDelim(dec[j])) j += 1;
            if (j == i) {
                i += 1;
                continue;
            }
            const word = dec[i..j];
            i = j;
            if (eqlCi(word, "Tf")) {
                if (last_name) |nm| font = nm;
                if (nums.items.len > 0) font_size = nums.items[nums.items.len - 1];
            } else if (eqlCi(word, "BT")) {
                sink.cur_x = 0;
                sink.cur_y = 0;
            } else if (eqlCi(word, "Td") or eqlCi(word, "TD")) {
                if (nums.items.len >= 2) {
                    sink.cur_x += nums.items[nums.items.len - 2];
                    sink.cur_y += nums.items[nums.items.len - 1];
                    sink.pending = true;
                }
            } else if (eqlCi(word, "Tm")) {
                if (nums.items.len >= 2) {
                    sink.cur_x = nums.items[nums.items.len - 2];
                    sink.cur_y = nums.items[nums.items.len - 1];
                    sink.pending = true;
                }
            } else if (eqlCi(word, "T*")) {
                sink.cur_y -= 1;
                sink.pending = true;
            } else if (std.mem.eql(u8, word, "Tj") or std.mem.eql(u8, word, "'") or std.mem.eql(u8, word, "\"")) {
                if (!std.mem.eql(u8, word, "Tj")) {
                    sink.cur_y -= 1;
                    sink.pending = true;
                }
                if (last_str) |ls| {
                    scratch.clearRetainingCapacity();
                    const adv = fonts.decode(ls, font, &scratch, font_size);
                    sink.emit(&scratch, adv, font_size);
                }
            } else if (std.mem.eql(u8, word, "TJ")) {
                if (has_arr) {
                    scratch.clearRetainingCapacity();
                    var space_pending = false;
                    var total_adv: ?f32 = if (font_size > 0) 0 else null;
                    for (arr.items) |it| {
                        switch (it) {
                            .str => |bs| {
                                if (space_pending and scratch.items.len > 0 and scratch.items[scratch.items.len - 1] != ' ' and scratch.items[scratch.items.len - 1] != '\n') scratch.append(g_alloc, ' ') catch {};
                                space_pending = false;
                                if (fonts.decode(bs, font, &scratch, font_size)) |a| {
                                    if (total_adv) |t| total_adv = t + a;
                                } else total_adv = null;
                            },
                            .num => |nv| {
                                if (nv <= -120) space_pending = true;
                                if (total_adv) |t| total_adv = t - nv * font_size / 1000;
                            },
                        }
                    }
                    sink.emit(&scratch, total_adv, font_size);
                }
            }
            nums.clearRetainingCapacity();
            arr.clearRetainingCapacity();
            has_arr = false;
            last_str = null;
            last_name = null;
        }
    }
    if (trim(sink.out.items).len == 0) return null;
    var cleaned: List(u8) = .empty;
    var wrote_any = false;
    var blank_between = false;
    var ls: usize = 0;
    while (ls <= sink.out.items.len) {
        const le = std.mem.indexOfScalar(u8, sink.out.items[ls..], '\n');
        const lend = if (le) |r| ls + r else sink.out.items.len;
        const line = trim(sink.out.items[ls..lend]);
        if (line.len == 0) {
            if (wrote_any) blank_between = true;
        } else {
            if (wrote_any) {
                cleaned.append(g_alloc, '\n') catch {};
                if (blank_between) cleaned.append(g_alloc, '\n') catch {};
            }
            for (line) |ch| {
                if ((ch == ' ' or ch == '\t') and cleaned.items.len > 0 and cleaned.items[cleaned.items.len - 1] == ' ') continue;
                cleaned.append(g_alloc, if (ch == '\t') ' ' else ch) catch {};
            }
            wrote_any = true;
            blank_between = false;
        }
        if (le == null) break;
        ls = lend + 1;
    }
    if (trim(cleaned.items).len == 0) return null;
    return cleaned.items;
}
const Page = struct { title: []const u8, text: []const u8 };
fn fetchPage(url: []const u8) ?Page {
    return fetchPageArchive(url, true);
}
fn waybackBody(url: []const u8) ?[]const u8 {
    const enc = percentEncode(url, false) catch return null;
    const avail_url = std.fmt.allocPrint(g_alloc, "https://archive.org/wayback/available?url={s}", .{enc}) catch return null;
    const av = get(avail_url) catch return null;
    if (!statusOk(av.status)) return null;
    const ts = jsonField(av.body, "timestamp") orelse return null;
    const snap = std.fmt.allocPrint(g_alloc, "https://web.archive.org/web/{s}id_/{s}", .{ ts, url }) catch return null;
    const f = get(snap) catch return null;
    if (statusOk(f.status) and f.body.len > 0) return f.body;
    return null;
}
fn pageFromBody(b: []const u8) ?Page {
    const head = b[0..@min(b.len, 4096)];
    if (std.mem.indexOf(u8, head, "%PDF-") != null) {
        return .{ .title = "", .text = pdfToText(b) orelse return null };
    }
    if (containsCi(head, "<html") or containsCi(head, "<!doctype") or containsCi(head, "<body")) {
        return .{ .title = titleOf(b) catch "", .text = bodyToText(b) catch return null };
    }
    if (std.mem.indexOfScalar(u8, head, 0) != null) return null;
    return .{ .title = "", .text = b };
}
fn fetchPageArchive(url: []const u8, allow_archive: bool) ?Page {
    var body: ?[]const u8 = null;
    var from_archive = false;
    if ((get(url) catch null)) |f| {
        g_last_fetch_status = @backingInt(f.status);
        if (statusOk(f.status) and f.body.len > 0) body = f.body;
    }
    if (body == null and allow_archive) {
        if (waybackBody(url)) |wb| {
            body = wb;
            from_archive = true;
        }
    }
    var page = pageFromBody(body orelse return null) orelse return null;
    if (!from_archive and allow_archive and trim(page.text).len < 50) {
        if (waybackBody(url)) |wb| {
            if (pageFromBody(wb)) |wp| {
                if (wp.text.len > page.text.len) page = wp;
            }
        }
    }
    return page;
}

fn addResult(list: *List(Res), title: []const u8, url: []const u8, snippet: []const u8, weight: f32, rank: usize) !void {
    const key = try normKey(url);
    for (list.items) |*r| {
        if (std.mem.eql(u8, r.key, key)) {
            r.score += weight / @as(f32, @floatFromInt(60 + rank));
            if (snippet.len > r.snippet.len) r.snippet = snippet;
            return;
        }
    }
    try list.append(g_alloc, .{
        .title = title,
        .url = url,
        .snippet = snippet,
        .key = key,
        .score = weight / @as(f32, @floatFromInt(60 + rank)),
    });
}
fn cleanSnippet(raw_html: []const u8) ![]const u8 {
    var txt = try stripInline(raw_html);
    const head_n = @min(txt.len, 40);
    if (indexOfCi(txt, " ago ", 0)) |m| {
        if (m <= head_n) {
            const rest = trim(txt[m + 5 ..]);
            if (rest.len > 0 and rest[0] == '-') {
                txt = trim(rest[1..]);
            } else if (std.mem.startsWith(u8, rest, "\u{2013}")) {
                txt = trim(rest[3..]);
            }
        }
    }
    if (std.mem.indexOf(u8, txt[0..@min(txt.len, 34)], " - ")) |m| {
        var has_digit = false;
        for (txt[0..m]) |c| {
            if (c >= '0' and c <= '9') has_digit = true;
        }
        if (has_digit) txt = trim(txt[m + 3 ..]);
    }
    return truncateWords(txt, 280);
}

fn citeUrl(inner: []const u8) ?[]const u8 {
    const c0 = indexOfCi(inner, "<cite", 0) orelse return null;
    const gt = std.mem.indexOfScalar(u8, inner[c0..], '>') orelse return null;
    const c1 = indexOfCi(inner, "</cite>", c0 + gt) orelse return null;
    const txt = stripInline(inner[c0 + gt + 1 .. c1]) catch return null;
    var out: List(u8) = .empty;
    var it = std.mem.splitSequence(u8, txt, "›");
    var first = true;
    while (it.next()) |part_raw| {
        const part = trim(part_raw);
        if (part.len == 0) continue;
        if (first) {
            first = false;
            if (!startsWithCi(part, "http")) out.appendSlice(g_alloc, "https://") catch return null;
            for (part) |c| {
                if (c != ' ') out.append(g_alloc, lower(c)) catch return null;
            }
        } else {
            if (std.mem.endsWith(u8, part, "…")) continue;
            out.append(g_alloc, '/') catch return null;
            out.appendSlice(g_alloc, percentEncode(part, true) catch return null) catch return null;
        }
    }
    if (out.items.len == 0) return null;
    return out.items;
}

fn parseBrave(body: []const u8, results: *List(Res)) !void {
    var pos: usize = 0;
    var added: usize = 0;
    var rank: usize = 0;
    while (indexOfCi(body, "/go/v1/", pos)) |m| {
        pos = m + 7;
        if (added >= 6) break;
        const tok_end = std.mem.indexOfScalar(u8, body[m..], '"') orelse continue;
        const go_url = try std.fmt.allocPrint(g_alloc, "https://search.brave.com{s}", .{body[m..][0..tok_end]});
        const a_start = lastIndexOf(body, "<a ", m) orelse continue;
        const a_end = indexOfCi(body, "</a>", tok_end + m) orelse continue;
        const inner = body[a_start..a_end];
        var title: []const u8 = "";
        if (indexOfCi(inner, "class=\"title", 0)) |tp| {
            if (indexOfCi(inner, "title=\"", tp)) |vp| {
                const vs = vp + 7;
                if (std.mem.indexOfScalar(u8, inner[vs..], '"')) |ve| {
                    title = try stripInline(inner[vs..][0..ve]);
                }
            }
        }
        if (title.len == 0) continue;
        const url = resolveRedirect(go_url) orelse citeUrl(inner) orelse go_url;
        const seg_end = @min(body.len, a_end + 1600);
        const snippet = try cleanSnippet(body[a_end + 4 .. seg_end]);
        try addResult(results, title, url, snippet, 1.0, rank);
        rank += 1;
        added += 1;
    }
}

const WikiHit = struct { index: u32, title: []const u8, extract: []const u8 };
fn parseWiki(body: []const u8, results: *List(Res)) !void {
    var hits: List(WikiHit) = .empty;
    var pos: usize = 0;
    while (hits.items.len < 5) {
        const tm = (std.mem.indexOf(u8, body[pos..], "\"title\":\"") orelse break) + pos;
        const tr = try jsonStringAt(body, tm + 9);
        const window_end = @min(body.len, tr.end + 64);
        const im = std.mem.indexOf(u8, body[tr.end..window_end], "\"index\":") orelse break;
        const num_start = tr.end + im + 8;
        var num_end = num_start;
        while (num_end < body.len and body[num_end] >= '0' and body[num_end] <= '9') num_end += 1;
        const idx = std.fmt.parseInt(u32, body[num_start..num_end], 10) catch 0;
        const em = std.mem.indexOf(u8, body[num_end..], "\"extract\":\"") orelse break;
        const er = try jsonStringAt(body, num_end + em + 11);
        try hits.append(g_alloc, .{ .index = idx, .title = tr.val, .extract = er.val });
        pos = er.end;
    }
    for (hits.items, 0..) |h, i| {
        var j = i;
        while (j > 0 and hits.items[j - 1].index > h.index) {
            hits.items[j] = hits.items[j - 1];
            j -= 1;
        }
        hits.items[j] = h;
    }
    for (hits.items, 0..) |h, rank| {
        const path = try percentEncode(h.title, true);
        const url = try std.fmt.allocPrint(g_alloc, "https://en.wikipedia.org/wiki/{s}", .{path});
        const snippet = truncateWords(try collapseWs(h.extract), 280);
        try addResult(results, h.title, url, snippet, 0.75, rank);
    }
}

fn parseMarginalia(body: []const u8, results: *List(Res)) !void {
    const Resp = struct {
        results: []const struct {
            url: []const u8,
            title: []const u8,
            description: []const u8 = "",
        },
    };
    const parsed = try std.json.parseFromSlice(Resp, g_alloc, body, .{ .ignore_unknown_fields = true });
    for (parsed.value.results, 0..) |r, rank| {
        if (r.title.len == 0 or !startsWithCi(r.url, "http")) continue;
        const snippet = truncateWords(try collapseWs(r.description), 280);
        try addResult(results, r.title, r.url, snippet, 0.8, rank);
    }
}

fn parseDDG(body: []const u8, results: *List(Res)) !void {
    var pos: usize = 0;
    var added: usize = 0;
    var attempts: usize = 0;
    while (std.mem.indexOf(u8, body[pos..], "uddg=")) |rel| {
        const m = pos + rel;
        pos = m + 5;
        attempts += 1;
        if (attempts > 30 or added >= 8) break;
        var url_end = m + 5;
        while (url_end < body.len and body[url_end] != '&' and body[url_end] != '"') url_end += 1;
        const raw = body[m + 5 .. url_end];
        if (raw.len < 10) continue;
        const url = percentDecode(raw) catch continue;
        if (!startsWithCi(url, "http")) continue;
        const gt = std.mem.indexOfScalar(u8, body[m..], '>') orelse continue;
        const t_start = m + gt + 1;
        const a_end = indexOfCi(body, "</a>", t_start) orelse continue;
        const title = try stripInline(body[t_start..a_end]);
        if (title.len == 0) continue;
        const win_end = @min(body.len, a_end + 1600);
        const win = body[a_end + 4 .. win_end];
        var snippet: []const u8 = "";
        if (indexOfCi(win, "result-snippet", 0) orelse indexOfCi(win, "result__snippet", 0)) |sp| {
            const g2 = std.mem.indexOfScalar(u8, win[sp..], '>') orelse continue;
            const s_start = sp + g2 + 1;
            const s_end = (indexOfCi(win, "</td>", s_start) orelse indexOfCi(win, "</a>", s_start) orelse win.len);
            snippet = try cleanSnippet(win[s_start..s_end]);
        } else {
            snippet = try cleanSnippet(win[0..@min(win.len, 600)]);
        }
        try addResult(results, title, url, snippet, 1.05, added);
        added += 1;
    }
}

fn parseMargHtml(body: []const u8, results: *List(Res)) !void {
    var pos: usize = 0;
    var added: usize = 0;
    while (added < 8) {
        const m = indexOfCi(body, "<h2", pos) orelse break;
        const a_start = indexOfCi(body, "<a ", m) orelse break;
        if (a_start > m + 600) {
            pos = m + 3;
            continue;
        }
        const hs = indexOfCi(body, "href=\"", a_start) orelse break;
        const url_start = hs + 6;
        const url_end = std.mem.indexOfScalar(u8, body[url_start..], '"') orelse break;
        const url = body[url_start..][0..url_end];
        const a_end_open = std.mem.indexOfScalar(u8, body[a_start..], '>') orelse break;
        const t_start = a_start + a_end_open + 1;
        const a_end = indexOfCi(body, "</a>", t_start) orelse break;
        pos = a_end + 4;
        if (indexOfCi(body[a_start..t_start], "rel=\"noopener", 0) == null) continue;
        if (eqlCi(hostOf(url), "search.marginalia.nu")) continue;
        if (!startsWithCi(url, "http")) continue;
        const title = try stripInline(body[t_start..a_end]);
        if (title.len == 0) continue;
        var snippet: []const u8 = "";
        const win_end = @min(body.len, a_end + 3000);
        const win = body[a_end + 4 .. win_end];
        if (indexOfCi(win, "<p", 0)) |pp| {
            if (std.mem.indexOfScalar(u8, win[pp..], '>')) |g2| {
                const s_start = pp + g2 + 1;
                const s_end = indexOfCi(win, "</p>", s_start) orelse win.len;
                snippet = try cleanSnippet(win[s_start..s_end]);
            }
        }
        try addResult(results, title, url, snippet, 0.85, added);
        added += 1;
    }
}

const stopwords = [_][]const u8{ "a", "an", "the", "of", "how", "what", "where", "when", "why", "who", "which", "whose", "whom", "did", "does", "do", "is", "are", "was", "were", "to", "in", "on", "for", "from", "with", "and", "or", "be", "been", "it", "its", "this", "that", "can", "i", "you", "me", "my", "about", "tell", "give", "please", "search", "find", "at", "by", "up", "we", "us", "vs", "no", "am", "as", "if", "so", "explained", "explain", "simply", "easily" };
fn isStop(w: []const u8) bool {
    return inList(&stopwords, w);
}
fn queryTerms(query: []const u8) ![][]const u8 {
    return queryTermsMax(query, 8);
}
fn queryTermsMax(query: []const u8, max_terms: usize) ![][]const u8 {
    var terms: List([]const u8) = .empty;
    var i: usize = 0;
    while (i < query.len and terms.items.len < max_terms) {
        while (i < query.len and !isAlnum(query[i]) and query[i] < 0x80 and query[i] != '\'' and query[i] != '-') i += 1;
        const start = i;
        while (i < query.len and (isAlnum(query[i]) or query[i] >= 0x80 or query[i] == '\'' or query[i] == '-')) i += 1;
        if (i - start < 2) continue;
        const w = trim(query[start..i]);
        if (isStop(w)) continue;
        var dup = false;
        for (terms.items) |t| {
            if (eqlCi(t, w)) dup = true;
        }
        if (!dup) try terms.append(g_alloc, w);
    }
    return terms.items;
}
fn shortQueryTerms(query: []const u8) ![][]const u8 {
    const generic = [_][]const u8{ "would", "could", "should", "shall", "will", "one", "make", "makes", "made", "get", "gets", "got", "use", "uses", "using", "used", "want", "wants", "need", "needs", "know", "like", "way", "thing", "things", "doesnt", "dont", "cant", "wont", "isnt", "arent", "really", "just", "much", "many", "also", "via", "per", "keep", "keeps", "getting", "even", "still", "already", "after", "before", "fix", "explain", "help", "building", "build", "handle", "handling", "implement", "implementing", "create", "creating", "difference", "differences", "between", "beginner", "beginners", "including", "each" };
    var out: List([]const u8) = .empty;
    for (try queryTermsMax(query, 24)) |t| {
        if (out.items.len >= 8) break;
        var drop = false;
        for (generic) |g| {
            if (eqlCi(t, g)) drop = true;
        }
        if (!drop) try out.append(g_alloc, t);
    }
    return out.items;
}
const Sent = struct { score: f32, text: []const u8, doc: usize, hits: usize = 0, pat: bool = false, tail: bool = false, spat: bool = false, won: bool = false };
fn termHit(hay: []const u8, needle: []const u8) ?usize {
    return termHitFrom(hay, needle, 0);
}
fn termHitFrom(hay: []const u8, needle: []const u8, start_pos: usize) ?usize {
    var pos: usize = start_pos;
    while (indexOfCi(hay, needle, pos)) |m| {
        const end_ok = m + needle.len >= hay.len or !isAlnum(hay[m + needle.len]) or (hay[m + needle.len] >= 'A' and hay[m + needle.len] <= 'Z');
        if ((m == 0 or !isAlnum(hay[m - 1])) and end_ok) return m;
        pos = m + 1;
    }
    return null;
}
const ordinal_words = [_][]const u8{ "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth" };
fn isOrdinalWord(w: []const u8) bool {
    return inList(&ordinal_words, w);
}
fn isNumericOrdinalToken(w: []const u8) bool {
    if (w.len <= 2 or !endsWithOrdSuffix(w)) return false;
    for (w[0 .. w.len - 2]) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
}
fn isSuperlativeWord(w: []const u8) bool {
    if (w.len >= 6 and eqlCi(w[w.len - 3 ..], "est")) return true;
    return inList(&[_][]const u8{ "best", "worst", "most", "least" }, w);
}
fn isNumberWord(w: []const u8) bool {
    return inList(&[_][]const u8{ "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "hundred", "thousand", "million", "billion" }, w);
}
fn nearWord(a: []const u8, b: []const u8) bool {
    if (a.len < 4 or b.len < 4) return false;
    if (a.len > b.len + 1 or b.len > a.len + 1) return false;
    if (a.len == b.len) {
        var diffs: usize = 0;
        var first_diff: usize = 0;
        var second_diff: usize = 0;
        for (a, b, 0..) |ca, cb, i| {
            if (lower(ca) != lower(cb)) {
                if (diffs == 0) first_diff = i;
                if (diffs == 1) second_diff = i;
                diffs += 1;
                if (diffs > 2) return false;
            }
        }
        if (diffs <= 1) return true;
        return second_diff == first_diff + 1 and lower(a[first_diff]) == lower(b[second_diff]) and lower(a[second_diff]) == lower(b[first_diff]);
    }
    const short = if (a.len < b.len) a else b;
    const long = if (a.len < b.len) b else a;
    var si: usize = 0;
    var li: usize = 0;
    var skipped = false;
    while (si < short.len and li < long.len) {
        if (lower(short[si]) == lower(long[li])) {
            si += 1;
            li += 1;
        } else {
            if (skipped) return false;
            skipped = true;
            li += 1;
        }
    }
    return true;
}
fn fuzzyTermHit(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return null;
    var i: usize = 0;
    while (nextTok(hay, &i)) |tk| {
        const s = tk.start;
        const tok = tk.tok;
        if (lower(tok[0]) == lower(needle[0]) and nearWord(tok, needle)) return s;
        if (needle.len >= 7) {
            if (tok.len == needle.len and eqlCi(tok[1..], needle[1..])) return s;
            if (tok.len == needle.len + 1 and tok.len > 2 and lower(tok[1]) == 'h' and eqlCi(tok[2..], needle[1..])) return s;
            if (needle.len == tok.len + 1 and needle.len > 2 and lower(needle[1]) == 'h' and eqlCi(tok[1..], needle[2..])) return s;
        }
    }
    return null;
}
fn tokenIsOtherTerm(text: []const u8, pos: usize, terms: []const []const u8, ti: usize) bool {
    var end = pos;
    while (end < text.len and isAlnum(text[end])) end += 1;
    const tok = text[pos..end];
    for (terms, 0..) |t2, tj| {
        if (tj != ti and eqlCi(tok, t2)) return true;
    }
    return false;
}
fn superlativeTermHit(hay: []const u8) ?usize {
    var i: usize = 0;
    while (nextTok(hay, &i)) |tk| {
        if (isSuperlativeWord(tk.tok)) return tk.start;
    }
    return null;
}
fn queryNeedsDigit(query: []const u8) bool {
    if (containsAnyCi(query, &.{ "how much", "how tall", "how high", "how many", "how old", "how far", "how long", "how heavy", "how fast", "how big", "price", "cost", "what year", "release date", "population" })) return true;
    if (containsCi(query, "convert")) {
        for (query) |ch| {
            if (ch >= '0' and ch <= '9') return true;
        }
    }
    const t = trim(query);
    var wi: usize = 0;
    while (wi < t.len and t[wi] != ' ' and t[wi] != '\t') wi += 1;
    if (eqlCi(t[0..wi], "when")) return true;
    return false;
}
fn isAbbrevDot(text: []const u8, dot: usize) bool {
    var s = dot;
    while (s > 0 and isAlnum(text[s - 1])) s -= 1;
    const w = text[s..dot];
    if (w.len == 0 or w.len == 1) return w.len == 1 and (s == 0 or text[s - 1] == '.');
    return inList(&.{ "rs", "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc", "approx", "dept", "fig", "al", "st", "ave" }, w);
}
fn yearExtreme(text: []const u8, want_max: bool) u32 {
    var best: u32 = 0;
    var i: usize = 0;
    while (i + 4 <= text.len) {
        const c = text[i];
        if (c >= '0' and c <= '9') {
            var j = i;
            while (j < text.len and text[j] >= '0' and text[j] <= '9') j += 1;
            if (j - i == 4) {
                const y = std.fmt.parseInt(u32, text[i..j], 10) catch 0;
                if (y >= 1900 and y <= 2099 and (best == 0 or (want_max and y > best) or (!want_max and y < best))) best = y;
            }
            i = j;
        } else i += 1;
    }
    return best;
}
fn maxYearIn(text: []const u8) u32 {
    return yearExtreme(text, true);
}
fn minYearIn(text: []const u8) u32 {
    return yearExtreme(text, false);
}
fn isOrdinalSuffix(s: []const u8) bool {
    if (s.len != 2) return false;
    const a = lower(s[0]);
    const b = lower(s[1]);
    return (a == 's' and b == 't') or (a == 'n' and b == 'd') or (a == 'r' and b == 'd') or (a == 't' and b == 'h');
}
fn endsWithOrdSuffix(t: []const u8) bool {
    if (t.len < 3) return false;
    return isOrdinalSuffix(t[t.len - 2 ..]);
}
fn bestSentences(text_in: []const u8, terms: []const []const u8, doc_bonus: f32, min_hits_req: usize, is_snip: bool, why_how: bool, need_digit: bool, recent_year: u32, current_val: bool, date_ask: bool, max_ver: [3]u32) ?Sent {
    var text = text_in;
    if (is_snip) {
        const t = trim(text);
        if (t.len > 0 and t[t.len - 1] != '.' and t[t.len - 1] != '!' and t[t.len - 1] != '?') {
            text = std.mem.concat(g_alloc, u8, &.{ t, "." }) catch text_in;
        }
    }
    var best: ?Sent = null;
    var start: usize = 0;
    var sidx: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '\n') {
            var merge = false;
            if (start < i and i - start <= 140) {
                var has_punct = false;
                var fi = start;
                while (fi < i) : (fi += 1) {
                    const fc = text[fi];
                    if ((fc == '.' or fc == '!' or fc == '?') and (fi + 1 >= i or text[fi + 1] == ' ' or text[fi + 1] == '\n')) has_punct = true;
                }
                if (!has_punct) {
                    const frag = text[start..i];
                    if (std.mem.indexOfScalar(u8, frag, '\n') == null and (std.mem.indexOfScalar(u8, frag, '(') != null or std.mem.indexOf(u8, frag, "::") != null)) {
                        for (terms) |t| {
                            if (termHit(frag, t) != null) merge = true;
                        }
                    }
                }
            }
            if (!merge) start = i + 1;
            i += 1;
            continue;
        }
        if ((c == '.' or c == '!' or c == '?') and (i + 1 >= text.len or text[i + 1] == ' ' or text[i + 1] == '\n') and !(c == '.' and isAbbrevDot(text, i))) {
            const cand = trim(text[start .. i + 1]);
            var disp = cand;
            if (std.mem.lastIndexOfScalar(u8, cand, '\n')) |nl| {
                const tail = trim(cand[nl + 1 ..]);
                if (tail.len >= 35) disp = tail;
            }
            var tail_weak = false;
            if (disp.len < cand.len) {
                var tail_hits: usize = 0;
                for (terms) |t| {
                    if (containsCi(disp, t) or (t.len >= 6 and containsCi(disp, t[0..6]))) tail_hits += 1;
                }
                if (tail_hits == 0) {
                    disp = cand;
                } else if (tail_hits < 2 and terms.len >= 2) {
                    tail_weak = true;
                } else if (terms.len >= 2) {
                    const lt = terms[terms.len - 1];
                    const lt_digit = allDigits(lt);
                    const lt_intent = inList(&.{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost", "work", "works" }, lt);
                    if (!lt_digit and !lt_intent and termHit(disp, lt) == null and !(lt.len >= 6 and containsCi(disp, lt[0..6])) and fuzzyTermHit(disp, lt) == null) tail_weak = true;
                }
            }
            const len = i + 1 - start;
            if (len >= 35 and len <= 420) {
                var score: f32 = doc_bonus;
                var hits: usize = 0;
                var term_hit_flags: [16]bool = @splat(false);
                var first_hit: usize = std.math.maxInt(usize);
                var last_hit: usize = 0;
                var last_term_ok = false;
                var counted_pos: [16]usize = undefined;
                var counted_n: usize = 0;
                var hit_pos: [16]usize = @splat(std.math.maxInt(usize));
                for (terms, 0..) |t, ti| {
                    var hp = termHit(cand, t);
                    if (hp == null and t.len >= 3) {
                        for ([_]usize{ t.len, @min(6, t.len), if (t.len > 5) @as(usize, 5) else t.len, if (t.len > 6) @as(usize, 4) else t.len }) |plen| {
                            if (hp != null) break;
                            if (plen == 0) continue;
                            var pos2: usize = 0;
                            while (indexOfCi(cand, t[0..plen], pos2)) |p| {
                                if (p > 0 and isAlnum(cand[p - 1])) {
                                    pos2 = p + 1;
                                    continue;
                                }
                                var wend = p + plen;
                                while (wend < cand.len and isAlnum(cand[wend])) wend += 1;
                                const suffix = cand[p + plen .. wend];
                                var ok = inList(&.{ "", "s", "es", "d", "ed", "ing", "ion", "ions", "ate", "ated", "ates", "ating", "er", "ers", "est", "ly", "ness", "ment", "ments", "ity", "y", "ies", "or", "ors", "ve" }, suffix);
                                if (ok and tokenIsOtherTerm(cand, p, terms, ti)) ok = false;
                                if (ok) {
                                    hp = p;
                                    break;
                                }
                                pos2 = p + 1;
                            }
                        }
                    }
                    if (hp == null and eqlCi(t, "old")) {
                        hp = termHit(cand, "age") orelse termHit(cand, "aged") orelse termHit(cand, "oldest");
                    }
                    if (hp == null) {
                        if (isSuperlativeWord(t)) hp = superlativeTermHit(cand);
                        if (hp == null) hp = fuzzyTermHit(cand, t);
                        if (hp) |p| {
                            if (tokenIsOtherTerm(cand, p, terms, ti)) hp = null;
                        }
                        if (hp == null and t.len >= 7) {
                            for ([_][]const u8{ "ations", "ation", "ating", "ated", "ates", "ings", "ing", "edly", "ed", "ions", "ion", "ness", "ment", "ate", "ies", "es", "ly", "s" }) |suf| {
                                if (t.len > suf.len + 4 and eqlCi(t[t.len - suf.len ..], suf)) {
                                    hp = fuzzyTermHit(cand, t[0 .. t.len - suf.len]);
                                    break;
                                }
                            }
                            if (hp) |p| {
                                if (tokenIsOtherTerm(cand, p, terms, ti)) hp = null;
                            }
                        }
                    }
                    if (hp) |p0| {
                        var cur: ?usize = p0;
                        while (cur) |curp| {
                            if (!tokenIsOtherTerm(cand, curp, terms, ti)) break;
                            cur = termHitFrom(cand, t, curp + 1);
                        }
                        hp = cur;
                    }
                    if (hp) |p| {
                        var pp = p;
                        var dup_pos = false;
                        for (counted_pos[0..counted_n]) |cp| {
                            if (cp == p) dup_pos = true;
                        }
                        if (dup_pos) {
                            if (termHitFrom(cand, t, p + 1)) |alt| {
                                var alt_dup = false;
                                for (counted_pos[0..counted_n]) |cp| {
                                    if (cp == alt) alt_dup = true;
                                }
                                if (!alt_dup) {
                                    pp = alt;
                                    dup_pos = false;
                                }
                            }
                        }
                        if (ti < term_hit_flags.len) {
                            term_hit_flags[ti] = true;
                            hit_pos[ti] = pp;
                        }
                        if (!dup_pos) {
                            if (counted_n < counted_pos.len) {
                                counted_pos[counted_n] = pp;
                                counted_n += 1;
                            }
                            score += 2.0;
                            hits += 1;
                        }
                        if (ti + 1 == terms.len) last_term_ok = true;
                        if (pp < first_hit) first_hit = pp;
                        if (pp > last_hit) last_hit = pp;
                    }
                }
                if (hits >= 2 and last_hit - first_hit < 120) score += 2.0;
                var phrase_found = false;
                if (terms.len >= 2) {
                    for (0..terms.len - 1) |pi| {
                        if (pi + 1 >= hit_pos.len) break;
                        const p0 = hit_pos[pi];
                        const p1 = hit_pos[pi + 1];
                        if (p0 == std.math.maxInt(usize) or p1 == std.math.maxInt(usize)) continue;
                        if (p1 > p0 and p1 - p0 <= terms[pi].len + 2) {
                            score += 1.5;
                            phrase_found = true;
                            break;
                        }
                    }
                }
                var boilerplate = tail_weak;
                if (containsAnyCi(disp, &.{ "view source", "jump to content", "printable version", "page information", "what links here", "related changes", "min read", "add us on", "subscribe", "cookie", "retrieved from", "↑", "click above", "click here", "watch this video", "wikimedia commons has media", "has media related to", "this page's", "this page’s", "step-by-step guide", "complete guide", "ultimate guide", "comprehensive guide", "in-depth guide", "common misconception", "misconception that", "common explanations include", "popular misconception", "it is a myth that", "historiography of", "modern historical debate", "historical debate around", "debate around the causes", "subject of controversy", "subject of debate", "prefer to speak of", "prefer to call", "often prefer to", "choose to call it", "this article", "this tutorial", "this guide", "my guide", "my tutorial", "this post explains", "go through this", "is a list of", "while researching ", "you may realize", "you may notice", "you may wonder", "this article will", "this guide will", "everything you need to know", "the good news is", "don't miss", "do not miss", "never miss", "provides an important update", "provides a useful summary", "this collection of original", "learning how to" })) boilerplate = true;
                if (!boilerplate and why_how) {
                    if (indexOfCi(cand, " because ", 0)) |bp2| {
                        const pre = cand[0..bp2];
                        if (containsCi(pre, "n't") or containsCi(pre, "n’t") or containsCi(pre, " not ") or containsCi(pre, " never ")) boilerplate = true;
                    }
                }
                if (!boilerplate) {
                    var qcolor: []const u8 = "";
                    for (terms) |t| {
                        if (inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, t)) qcolor = t;
                    }
                    if (qcolor.len > 0) {
                        var seen: usize = 0;
                        var ci3: usize = 0;
                        while (seen < 8) {
                            const tk = nextTok(cand, &ci3) orelse break;
                            seen += 1;
                            if (inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, tk.tok) and !eqlCi(tk.tok, qcolor)) boilerplate = true;
                        }
                    }
                }
                if (!boilerplate and containsCi(cand, "(19") or (!boilerplate and containsCi(cand, "(20"))) {
                    var drun: usize = 0;
                    var has_long_digit_run = false;
                    for (cand) |ch| {
                        if (ch >= '0' and ch <= '9') {
                            drun += 1;
                            if (drun >= 9) has_long_digit_run = true;
                        } else drun = 0;
                    }
                    if (has_long_digit_run) boilerplate = true;
                }
                if (!boilerplate and (containsCi(disp, "derivation of the word") or containsCi(disp, "etymology of the word") or containsCi(disp, "etymology of the name"))) {
                    const etym_asked = anyInList(terms, &.{ "etymology", "derivation", "etymological" });
                    if (!etym_asked) boilerplate = true;
                }
                if (!boilerplate) {
                    var origin_ask = false;
                    for (terms) |t| {
                        if (startsWithCi(t, "origin")) origin_ask = true;
                    }
                    if (origin_ask) {
                        if (containsAnyCi(disp, &.{ "matter of dispute", "matter of debate", "exact origin", "origin is disputed", "origin is unknown", "origin remains", "remains disputed" })) boilerplate = true;
                    }
                }
                if (!boilerplate and terms.len >= 2) {
                    for ([_][]const u8{ "flight back", "way back", "way home", "return flight", "trip back", "journey back", "heading back", "on the way back" }) |rp| {
                        if (!containsCi(disp, rp)) continue;
                        const pa = termHit(disp, terms[terms.len - 2]);
                        const pb = termHit(disp, terms[terms.len - 1]);
                        if (!(pa != null and pb != null and pa.? < pb.?)) boilerplate = true;
                    }
                }
                const cand_digit_early = anyDigit(cand);
                if (containsAny(cand, &.{ "//", "->", "{", "}", "\\" })) boilerplate = true;
                for ([_][]const u8{ " the.", " a.", " an.", " to.", " and.", " or.", " of.", " is.", " are.", " with.", " for." }) |suf| {
                    if (disp.len > suf.len and eqlCi(disp[disp.len - suf.len ..], suf)) boilerplate = true;
                }
                if (!cand_digit_early and std.mem.indexOf(u8, cand, " = ") != null) boilerplate = true;
                if (!boilerplate and need_digit and containsCi(disp, "need to know")) boilerplate = true;
                {
                    var toks: usize = 0;
                    var caps: usize = 0;
                    var has_aux = false;
                    var ti2: usize = 0;
                    while (nextTok(cand, &ti2)) |tk| {
                        if (inList(&.{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would", "stands", "means" }, tk.tok)) has_aux = true;
                        if (tk.tok.len >= 3 and std.ascii.isAlphabetic(tk.tok[0])) {
                            toks += 1;
                            if (tk.tok[0] >= 'A' and tk.tok[0] <= 'Z') caps += 1;
                        }
                    }
                    if (toks >= 4 and caps * 2 >= toks) {
                        if (!has_aux) {
                            var has_num = false;
                            var ni: usize = 0;
                            while (ni + 1 < cand.len) : (ni += 1) {
                                if (cand[ni] >= '0' and cand[ni] <= '9' and cand[ni + 1] >= '0' and cand[ni + 1] <= '9') has_num = true;
                            }
                            if (!has_num) boilerplate = true;
                        }
                    }
                    if (!has_aux and disp.len > 30) {
                        if (std.mem.lastIndexOf(u8, disp, " on ")) |op| {
                            const tail = trim(disp[op + 4 ..]);
                            var tw: usize = 0;
                            while (tw < tail.len and tail[tw] != ' ' and tail[tw] != '.') tw += 1;
                            if (tw > 0 and tw + 2 >= tail.len and tail[0] >= 'A' and tail[0] <= 'Z') boilerplate = true;
                        }
                    }
                }
                var restate = false;
                {
                    var ttoks: usize = 0;
                    var tmatched: usize = 0;
                    var first_tok: []const u8 = "";
                    var ti6: usize = 0;
                    while (nextTok(disp, &ti6)) |tk| {
                        const tok = tk.tok;
                        if (tok.len < 3) continue;
                        if (first_tok.len == 0) first_tok = tok;
                        ttoks += 1;
                        for (terms) |t| {
                            var m = eqlCi(tok, t) or nearWord(tok, t);
                            if (!m and tok.len >= 5 and t.len >= 5 and startsWithCi(tok, t[0..5])) m = true;
                            if (m) {
                                tmatched += 1;
                                break;
                            }
                        }
                    }
                    if (ttoks >= 6 and tmatched * 100 >= ttoks * 50 and terms.len > 0 and first_tok.len > 0) {
                        const t0 = terms[0];
                        if (eqlCi(first_tok, t0) or nearWord(first_tok, t0) or (first_tok.len >= 5 and t0.len >= 5 and startsWithCi(first_tok, t0[0..5]))) restate = true;
                    }
                }
                if (startsWithAnyCi(disp, &.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial", "In this guide", "This guide ", "In this post", "This post ", "We compare ", "We look at ", "We have written ", "We explain ", "Here are ", "Here is ", "Here, ", "Shows ", "Read a ", "Read the ", "Read ", "Compare ", "Explore ", "Discover ", "Check the ", "Learn how ", "Learn to ", "Learn the ", "Learn who ", "Learn what ", "Learn why ", "Learn when ", "Learn about ", "Let's ", "Let’s ", "Let us ", "Below is ", "Below are ", "The following is ", "The following are ", "The following table ", "The following chart ", "The following list ", "Also check out ", "Check out ", "Contents ", "Test your ", "Take the Quiz", "Complete ", "The complete ", "Your complete " })) boilerplate = true;
                if (!boilerplate) {
                    if (std.mem.indexOf(u8, disp, ": ")) |colon| {
                        if (colon <= 45) {
                            const hasAux = struct {
                                fn f(seg: []const u8) bool {
                                    var si: usize = 0;
                                    while (nextTok(seg, &si)) |tk| {
                                        if (inList(&.{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would", "stands", "means" }, tk.tok)) return true;
                                    }
                                    return false;
                                }
                            }.f;
                            const after = trim(disp[colon + 2 ..]);
                            var after_commas: usize = 0;
                            for (after) |ch| {
                                if (ch == ',') after_commas += 1;
                            }
                            const title_lead = startsWithCi(after, "a ") or startsWithCi(after, "an ") or startsWithCi(after, "the ") or startsWithCi(after, "this ") or startsWithCi(after, "its ") or containsCi(disp[0..colon], " vs ") or containsCi(disp[0..colon], " versus ") or after_commas >= 2;
                            if (!hasAux(disp[0..colon]) and !hasAux(after) and title_lead) boilerplate = true;
                        }
                    }
                }
                {
                    var di2: usize = 0;
                    if (nextTok(disp, &di2)) |ftk| {
                        if (ftk.tok[0] >= 'a' and ftk.tok[0] <= 'z' and std.mem.indexOfScalar(u8, cand, '\n') == null) {
                            var has_upper = false;
                            for (ftk.tok) |ch| {
                                if (ch >= 'A' and ch <= 'Z') has_upper = true;
                            }
                            if (!has_upper) boilerplate = true;
                        }
                    }
                    if (disp.len > 0 and disp[0] == '"') boilerplate = true;
                }
                const is_question = std.mem.indexOfScalar(u8, cand, '?') != null;
                const pat_found = containsAnyCi(cand, &.{ " is a ", " is an ", " is the ", " been the ", " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for" });
                var strong_pat_found = false;
                if (containsAnyCi(cand, &.{ " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for" })) strong_pat_found = true;
                var causal_found = false;
                if (containsAnyCi(cand, &.{ " occurs when", " because ", " due to ", " caused by", " install", " missing", " leads to" })) causal_found = true;
                var sup_neg = false;
                {
                    var has_sup = false;
                    for (terms) |t| {
                        if (isSuperlativeWord(t)) has_sup = true;
                    }
                    if (has_sup) {
                        var query_has_ordinal = false;
                        for (terms) |t| {
                            if (isOrdinalWord(t)) query_has_ordinal = true;
                            if (t.len > 2 and allDigits(t[0 .. t.len - 2]) and endsWithOrdSuffix(t)) query_has_ordinal = true;
                        }
                        if (!query_has_ordinal) {
                            {
                                var fi: usize = 0;
                                const ftok = nextTok(disp, &fi);
                                const has_version_term = anyInList(terms, &.{"version"});
                                if (!has_version_term and ftok != null and isSuperlativeWord(ftok.?.tok) and !pat_found and !containsCi(disp, " is ") and !containsCi(disp, " are ") and !containsCi(disp, " was ") and !containsCi(disp, " were ")) sup_neg = true;
                            }
                            var oi: usize = 0;
                            var prev_ordinal = false;
                            while (nextTok(cand, &oi)) |tk| {
                                const w = tk.tok;
                                if (prev_ordinal and isSuperlativeWord(w)) sup_neg = true;
                                prev_ordinal = isOrdinalWord(w) or isNumericOrdinalToken(w);
                            }
                            const query_has_base = anyInList(terms, &.{ "base", "measured" });
                            if (!query_has_base) {
                                if (containsAnyCi(cand, &.{ "base to peak", "from base", "ocean floor", "sea floor", "seafloor", "submarine base", "measured from", "measured this way", "when measured" })) sup_neg = true;
                            }
                            for ([_][2][]const u8{ .{ "in the sea", "sea" }, .{ "in the ocean", "ocean" }, .{ "on land", "land" }, .{ "in the air", "air" } }) |qp| {
                                const q_has = inList(terms, qp[1]);
                                if (!q_has and containsCi(cand, qp[0])) sup_neg = true;
                            }
                            if (recent_year > 0 and (containsCi(cand, "was the") or containsCi(cand, "was once the") or containsCi(cand, "were the"))) {
                                if (indexOfCi(cand, "until ", 0)) |up| {
                                    var uy: u32 = 0;
                                    var uj = up + 6;
                                    while (uj < cand.len and uj < up + 10 and cand[uj] >= '0' and cand[uj] <= '9') : (uj += 1) {
                                        uy = uy * 10 + (cand[uj] - '0');
                                    }
                                    if (uj == up + 10 and uy > 0 and uy < recent_year) sup_neg = true;
                                }
                            }
                        }
                    }
                }
                const want_fav = anyInList(terms, &.{ "favourites", "favorites", "favourite", "favorite" });
                var want_won_year = false;
                if (anyInList(terms, &.{ "won", "win", "wins" })) {
                    for (terms) |t| {
                        if (t.len == 4 and allDigits(t) and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) want_won_year = true;
                    }
                }
                var reach_neg = false;
                var won_ok = false;
                {
                    const has_won = anyInList(terms, &.{ "won", "win", "wins" });
                    if (has_won and containsCi(cand, "to reach") and containsCi(cand, "final")) reach_neg = true;
                    const has_recent = anyInList(terms, &.{ "recent", "latest", "current", "last" });
                    if (has_won and has_recent and (containsCi(cand, "had won") or containsCi(cand, "once before") or containsCi(cand, "previous"))) reach_neg = true;
                    if (has_won and has_recent and recent_year > 0) {
                        const cy = maxYearIn(cand);
                        if (cy == 0 or cy < recent_year) reach_neg = true;
                    }
                    if (has_won) {
                        var has_win_token = false;
                        if (containsAnyCi(cand, &.{ " won ", " won.", " win ", " win.", " wins ", "'s win", " beat ", " beaten ", " defeated ", " defeating", " beating", "winning", "victory", "winner", " crowned ", " awarded", " went to ", " prevailed", " triumphed", " claimed " })) has_win_token = true;
                        if (!has_win_token) {
                            reach_neg = true;
                        } else {
                            var year_ok = true;
                            for (terms) |t| {
                                if (t.len == 4 and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) {
                                    const all_digit = allDigits(t);
                                    if (!all_digit) continue;
                                    var ci4: usize = 0;
                                    while (ci4 + 4 <= cand.len) {
                                        const ch = cand[ci4];
                                        if (ch >= '0' and ch <= '9') {
                                            var j4 = ci4;
                                            while (j4 < cand.len and cand[j4] >= '0' and cand[j4] <= '9') j4 += 1;
                                            if (j4 - ci4 == 4 and (std.mem.startsWith(u8, cand[ci4..j4], "19") or std.mem.startsWith(u8, cand[ci4..j4], "20")) and !eqlCi(cand[ci4..j4], t)) {
                                                const historical = ci4 >= 6 and eqlCi(cand[ci4 - 6 .. ci4], "since ");
                                                if (!historical) year_ok = false;
                                            }
                                            ci4 = j4;
                                        } else ci4 += 1;
                                    }
                                }
                            }
                            if (year_ok) won_ok = true;
                        }
                    }
                    if (!want_fav and containsAnyCi(cand, &.{ "favourites to win", "favorites to win", "expected to win", "hoping to win", "aims to win", "aim to win" })) reach_neg = true;
                    for (terms) |t| {
                        if (t.len == 4 and allDigits(t) and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) {
                            if (containsCi(cand, "previously")) reach_neg = true;
                            if (!containsCi(cand, t) and !containsAnyCi(cand, &.{ "final", "title", "champion" }) and !containsCi(cand, " won ") and !containsCi(cand, " won.")) reach_neg = true;
                        }
                    }
                }
                var invented_neg = false;
                {
                    const want_invented = anyInList(terms, &.{ "invented", "invent", "invention", "inventor" });
                    if (want_invented and (containsCi(cand, "improved ") or containsCi(cand, "improvement"))) invented_neg = true;
                }
                var fav_ok = true;
                if (want_fav and !containsAnyCi(cand, &.{ "favourit", "favorit" })) fav_ok = false;
                var stale_neg = false;
                if (current_val) {
                    const cy_hi = maxYearIn(cand);
                    const cy_lo = minYearIn(cand);
                    if (cy_hi > 0 and recent_year > cy_hi + 2) stale_neg = true;
                    if (cy_lo > 0 and cy_hi > cy_lo + 10) stale_neg = true;
                }
                var diff_ok = true;
                {
                    const is_diff = anyInList(terms, &.{ "difference", "differences", "compare", "comparison", "differ" });
                    if (is_diff) {
                        diff_ok = false;
                        if (containsAnyCi(cand, &.{ "whereas", "while", "unlike", "however", "contrast", "on the other hand" })) diff_ok = true;
                        var di3: usize = 0;
                        while (nextTok(cand, &di3)) |tk| {
                            const dw = tk.tok;
                            if (inList(&.{ "differ", "differs", "differed", "different", "differing", "differently" }, dw)) diff_ok = true;
                        }
                        if (hits >= 2 and pat_found) diff_ok = true;
                        if (hits >= 2 and (containsCi(cand, "n't") or containsCi(cand, "n’t") or containsCi(cand, " does not ") or containsCi(cand, " is not ") or containsCi(cand, " are not "))) diff_ok = true;
                    }
                }
                const cand_has_digit = anyDigit(cand);
                var digit_ok = false;
                var year_tok = false;
                {
                    var ti4: usize = 0;
                    while (nextTok(cand, &ti4)) |tk| {
                        const ts4 = tk.start;
                        const tok = tk.tok;
                        const tok_digit = anyDigit(tok);
                        if (tok.len == 4) {
                            const all_d = allDigits(tok);
                            if (all_d) year_tok = true;
                        }
                        if (!tok_digit and !isNumberWord(tok)) continue;
                        if (tok.len == 4 and (std.mem.startsWith(u8, tok, "19") or std.mem.startsWith(u8, tok, "20"))) {
                            const all_digit = allDigits(tok);
                            if (all_digit) continue;
                        }
                        const is_term = inList(terms, tok);
                        if (!is_term and (!tok_digit or tok.len == 1)) {
                            const tokMatches = struct {
                                fn f(w: []const u8, t: []const u8) bool {
                                    if (eqlCi(w, t)) return true;
                                    if (w.len == t.len + 1 and eqlCi(w[0..t.len], t) and (w[t.len] == 's' or w[t.len] == 'S')) return true;
                                    if (t.len == w.len + 1 and eqlCi(t[0..w.len], w) and (t[w.len] == 's' or t[w.len] == 'S')) return true;
                                    const m = @min(w.len, t.len);
                                    var p: usize = 0;
                                    while (p < m and lower(w[p]) == lower(t[p])) p += 1;
                                    if (p >= 4 and p + 2 >= m) return true;
                                    return false;
                                }
                            }.f;
                            var pe = ts4;
                            while (pe > 0 and !isAlnum(cand[pe - 1])) pe -= 1;
                            var ps = pe;
                            while (ps > 0 and isAlnum(cand[ps - 1])) ps -= 1;
                            var ns = ti4;
                            while (ns < cand.len and !isAlnum(cand[ns])) ns += 1;
                            var ne = ns;
                            while (ne < cand.len and isAlnum(cand[ne])) ne += 1;
                            var adjacent = false;
                            for (terms) |t| {
                                if (tokMatches(cand[ps..pe], t) or tokMatches(cand[ns..ne], t)) adjacent = true;
                            }
                            if (!adjacent) continue;
                        }
                        if (!is_term) digit_ok = true;
                    }
                }
                const want_date = date_ask or anyInList(terms, &.{ "date", "year" });
                if (want_date) {
                    digit_ok = year_tok;
                    if (containsAnyCi(cand, &.{ "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" })) digit_ok = true;
                }
                if (need_digit) {
                    const want_len = anyInList(terms, &.{ "tall", "high", "deep", "wide", "far", "big", "large", "long", "fast" });
                    const want_mass = inList(terms, "heavy");
                    const want_time = anyInList(terms, &.{ "long", "old" });
                    const want_money = anyInList(terms, &.{ "cost", "costs", "price", "prices" });
                    if (want_len or want_mass or want_time or want_money) {
                        var unit_ok = false;
                        var prev_has_digit = false;
                        var prev_tok: []const u8 = "";
                        var prevprev_tok: []const u8 = "";
                        var ui: usize = 0;
                        while (nextTok(cand, &ui)) |tk| {
                            const uw = tk.tok;
                            var uw_is_unit = false;
                            if (want_len and inList(&.{ "m", "metre", "metres", "meter", "meters", "ft", "foot", "feet", "yard", "yards", "inch", "inches", "cm", "mm", "km", "mile", "miles", "mph", "kph" }, uw)) uw_is_unit = true;
                            if (want_mass and inList(&.{ "kg", "kilogram", "kilograms", "g", "gram", "grams", "mg", "lb", "lbs", "pound", "pounds", "ton", "tons", "tonne", "tonnes", "ounce", "ounces", "oz" }, uw)) uw_is_unit = true;
                            if (want_time and inList(&.{ "year", "years", "month", "months", "day", "days", "hour", "hours", "minute", "minutes", "second", "seconds", "week", "weeks" }, uw)) uw_is_unit = true;
                            if (want_time and inList(terms, "old") and !inList(&.{ "year", "years" }, uw)) uw_is_unit = false;
                            if (want_money and inList(&.{ "usd", "dollars", "dollar", "euros", "euro", "pounds", "pound", "gbp", "eur", "cents", "cent" }, uw)) uw_is_unit = true;
                            if (uw_is_unit and prev_has_digit and !eqlCi(prevprev_tok, "age") and !eqlCi(prevprev_tok, "ages") and !eqlCi(prevprev_tok, "aged")) unit_ok = true;
                            prev_has_digit = isNumberWord(uw) or anyDigit(uw);
                            prevprev_tok = prev_tok;
                            prev_tok = uw;
                        }
                        if (want_money and !unit_ok) {
                            var mi: usize = 0;
                            while (mi + 1 < cand.len) : (mi += 1) {
                                if (cand[mi] == '$' and cand[mi + 1] >= '0' and cand[mi + 1] <= '9') unit_ok = true;
                            }
                        }
                        if (want_money and unit_ok) {
                            var any_amt = false;
                            var all_off = true;
                            var mi2: usize = 0;
                            while (mi2 < cand.len) {
                                if (cand[mi2] == '$' and mi2 + 1 < cand.len and cand[mi2 + 1] >= '0' and cand[mi2 + 1] <= '9') {
                                    any_amt = true;
                                    var mj = mi2 + 1;
                                    while (mj < cand.len and ((cand[mj] >= '0' and cand[mj] <= '9') or cand[mj] == ',' or cand[mj] == '.')) mj += 1;
                                    while (mj < cand.len and cand[mj] == ' ') mj += 1;
                                    if (!(mj + 2 < cand.len and eqlCi(cand[mj..][0..3], "off") and (mj + 3 >= cand.len or !isAlnum(cand[mj + 3])))) all_off = false;
                                    mi2 = mj;
                                } else mi2 += 1;
                            }
                            if (any_amt and all_off) unit_ok = false;
                        }
                        if (unit_ok) digit_ok = true else digit_ok = false;
                        if (unit_ok and want_time) {
                            const wants_last = anyInList(terms, &.{ "last", "duration", "lasts" });
                            if (wants_last) {
                                var dur_ctx = false;
                                if (containsAnyCi(cand, &.{ "last", "duration", "wane", "efficacy", "effectiveness", "protection", "immune", "antibod", "persist", "decline", "fade", "expir" })) dur_ctx = true;
                                if (!dur_ctx) digit_ok = false;
                                if (containsCi(cand, "long covid") or containsCi(cand, "long-covid")) digit_ok = false;
                            }
                        }
                    }
                }
                if (need_digit) {
                    for (terms, 0..) |t, ti| {
                        if (t.len < 3) continue;
                        const all_d = allDigits(t);
                        if (all_d and (ti >= term_hit_flags.len or !term_hit_flags[ti])) digit_ok = false;
                    }
                }
                var proper_ok = true;
                for (terms, 0..) |t, ti| {
                    if (terms.len > 4) continue;
                    if (ti == 0 or t.len < 2 or t[0] < 'A' or t[0] > 'Z') continue;
                    if (ti >= term_hit_flags.len or !term_hit_flags[ti]) proper_ok = false;
                }
                if (!last_term_ok and terms.len > 0) {
                    const lt2 = terms[terms.len - 1];
                    if (lt2.len == 4 and (std.mem.startsWith(u8, lt2, "19") or std.mem.startsWith(u8, lt2, "20"))) {
                        const all_digit = allDigits(lt2);
                        if (all_digit) last_term_ok = true;
                    }
                }
                var version_ok = true;
                {
                    const want_version = inList(terms, "version");
                    const want_number = anyInList(terms, &.{ "latest", "stable", "current", "newest", "recent" });
                    if (want_version) {
                        var dotted = false;
                        var vi: usize = 0;
                        while (vi + 2 < cand.len) : (vi += 1) {
                            if (cand[vi] >= '0' and cand[vi] <= '9' and cand[vi + 1] == '.' and cand[vi + 2] >= '0' and cand[vi + 2] <= '9') dotted = true;
                        }
                        if (!dotted and (want_number or !containsCi(cand, "version"))) version_ok = false;
                        if (want_number and dotted and (max_ver[0] != 0 or max_ver[1] != 0)) {
                            const cv = versionParts(cand);
                            const older = cv[0] == max_ver[0] and verOrd(cv, max_ver) == .lt;
                            if (older) {
                                version_ok = false;
                            } else {
                                last_term_ok = true;
                                proper_ok = true;
                            }
                        }
                        if (want_number) {
                            if (containsAnyCi(cand, &.{ "is almost here", "almost here", "expected in the coming", "coming weeks", "coming soon", "will be released", "expected to be released", "not yet released", "upcoming release" })) version_ok = false;
                        }
                    }
                }
                if (terms.len >= 5 and hits >= min_hits_req) last_term_ok = true;
                if (!last_term_ok and hits >= min_hits_req and terms.len > 0) {
                    const lt3 = terms[terms.len - 1];
                    if (inList(&.{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had" }, lt3)) last_term_ok = true;
                }
                if (!last_term_ok and strong_pat_found and hits >= min_hits_req and terms.len >= 2) last_term_ok = true;
                if (!last_term_ok and terms.len == 2 and hits == 1 and pat_found and term_hit_flags[0] and !term_hit_flags[1]) {
                    const lt4 = terms[1];
                    if (inList(&.{ "work", "works", "meaning", "mean", "means", "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }, lt4)) last_term_ok = true;
                }
                if (!last_term_ok and phrase_found and pat_found and hits >= min_hits_req) last_term_ok = true;
                if (!last_term_ok and need_digit and cand_has_digit and terms.len > 0) {
                    const lt = terms[terms.len - 1];
                    if (inList(&.{ "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }, lt)) last_term_ok = true;
                }
                if (!last_term_ok and why_how and causal_found and hits >= 1) last_term_ok = true;
                var last2_ok = false;
                if (terms.len >= 2 and hits >= 2) {
                    const li = terms.len - 1;
                    if (li < term_hit_flags.len and term_hit_flags[li] and term_hit_flags[li - 1]) last2_ok = true;
                }
                var distinct_ok = true;
                if (terms.len >= 3) {
                    var distinct_total: usize = 0;
                    var distinct_hit: usize = 0;
                    for (terms, 0..) |t, ti| {
                        if (t.len < 4 and !anyDigit(t)) continue;
                        if (inList(&.{ "systematic", "review", "evidence", "study", "studies", "research", "analysis", "effect", "effects", "benefit", "benefits", "result", "results" }, t)) continue;
                        distinct_total += 1;
                        _ = ti;
                        if (termHit(cand, t) != null) distinct_hit += 1;
                    }
                    if (distinct_total >= 2 and distinct_hit == 0) distinct_ok = false;
                }
                if (hits > 0 and distinct_ok and fav_ok and (!want_won_year or won_ok) and last_term_ok and proper_ok and version_ok and diff_ok and !sup_neg and !reach_neg and !invented_neg and !stale_neg and (!need_digit or digit_ok) and (hits >= min_hits_req or (terms.len == 2 and hits == 1 and pat_found) or (terms.len == 2 and hits == 1 and causal_found) or (hits >= 1 and hits + 1 >= min_hits_req and min_hits_req <= 2 and strong_pat_found) or (why_how and causal_found and hits >= 1 and terms.len >= 2 and terms.len <= 6) or (won_ok and hits >= 2) or (last2_ok and hits + 1 >= min_hits_req)) and !boilerplate and !restate and !is_question) {
                    const has_digit = cand_has_digit;
                    if (has_digit and need_digit) score += 1.5;
                    if (date_ask and !year_tok) score -= 4.0;
                    {
                        const query_not = anyInList(terms, &.{"not"});
                        if (query_not) {
                            var cand_not = false;
                            var ni2: usize = 0;
                            while (nextTok(cand, &ni2)) |tk| {
                                const nw = tk.tok;
                                if (eqlCi(nw, "not") or eqlCi(nw, "no") or eqlCi(nw, "never")) cand_not = true;
                                if (ni2 + 1 < cand.len and cand[ni2] == '\'' and (cand[ni2 + 1] == 't' or cand[ni2 + 1] == 'T')) cand_not = true;
                            }
                            if (!cand_not) score -= 6.0;
                        }
                    }
                    if (pat_found) score += 2.0;
                    if (strong_pat_found and hits == 1) score += 2.0;
                    if (won_ok and hits <= 2) score += 2.0;
                    {
                        var ti: usize = 0;
                        const first_tok = if (nextTok(disp, &ti)) |tk| tk.tok else "";
                        if (terms.len > 0 and (eqlCi(first_tok, terms[0]) or fuzzyTermHit(first_tok, terms[0]) != null)) score += 3.0;
                    }
                    if (causal_found and why_how and terms.len >= 2) {
                        const has_many_much = anyInList(terms, &.{ "many", "much" });
                        if (!has_many_much) score += 5.0;
                    }
                    if (startsWithAnyCi(disp, &.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial" })) score -= 3.0;
                    if (is_snip and std.mem.indexOfScalar(u8, text, '?') != null) score -= 3.0;
                    if (startsWithAnyCi(disp, &.{ "He ", "She ", "They ", "This ", "These ", "Those ", "It ", "My ", "I " })) score -= 2.5;
                    if (disp.len > 5 and std.ascii.isDigit(disp[0]) and std.ascii.isDigit(disp[1]) and std.ascii.isDigit(disp[2]) and std.ascii.isDigit(disp[3]) and disp[4] == ':') score -= 3.0;
                    score -= @as(f32, @floatFromInt(cand.len)) / 90.0;
                    if (cand.len > 320) score -= 3.0 else if (cand.len > 220) score -= 1.5;
                    if (!is_snip) {
                        if (start < 300) score += 3.0 else if (start < 1200) score += 1.0;
                    }
                    if (best == null or score > best.?.score) best = .{ .score = score, .text = disp, .doc = 0, .hits = hits, .pat = pat_found or causal_found, .tail = last2_ok, .spat = strong_pat_found, .won = won_ok };
                }
            }
            sidx += 1;
            i += 1;
            while (i < text.len and (text[i] == ' ' or text[i] == '\n')) i += 1;
            start = i;
            continue;
        }
        i += 1;
    }
    return best;
}
fn salientTokens(sentence: []const u8, terms: []const []const u8, out: *List([]const u8)) !void {
    var i: usize = 0;
    while (nextTok(sentence, &i)) |tk| {
        const w = tk.tok;
        if (w.len < 2) continue;
        const has_digit = anyDigit(w);
        const in_terms = inList(terms, w);
        if (has_digit or (w.len >= 5 and !in_terms and !isStop(w))) {
            const dup = inList(out.items, w);
            if (!dup) try out.append(g_alloc, w);
        }
    }
}

fn sharedLongTokens(a: []const u8, b: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (nextTok(a, &i)) |ta| {
        const w = ta.tok;
        if (w.len < 4 or isStop(w)) continue;
        var dup = false;
        var j: usize = 0;
        while (nextTok(a, &j)) |tb| {
            if (eqlCi(tb.tok, w)) dup = true;
            if (tb.start >= ta.start) break;
        }
        if (dup) continue;
        var k: usize = 0;
        while (nextTok(b, &k)) |tk| {
            if (eqlCi(tk.tok, w)) {
                count += 1;
                break;
            }
        }
    }
    return count;
}

const loc_codes = [_][]const u8{ "ko", "de", "es", "fr", "ja", "ru", "it", "ar", "hi", "pt", "pt-br", "zh-cn", "zh-tw", "zh-hans", "zh-hant" };
fn isLocalizedFirstLabel(host: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, host, '.') orelse return false;
    return inList(&loc_codes, host[0..dot]);
}
fn isCommunityHost(host: []const u8) bool {
    return startsWithAnyCi(host, &.{ "users.", "forum.", "community.", "discuss.", "blog." });
}
fn ecoHostOk(host: []const u8, eco: []const u8) bool {
    return containsCi(host, eco) and !isLocalizedSubdomain(host, eco) and !isCommunityHost(host);
}
fn isDocsishUrl(url: []const u8) bool {
    return startsWithCi(hostOf(url), "docs.") or indexOfCi(url, "/docs/", 0) != null or indexOfCi(url, "/documentation/", 0) != null;
}
fn hostHasEcoName(host: []const u8, name: []const u8) bool {
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |lab| {
        if (lab.len < name.len or !eqlCi(lab[0..name.len], name)) continue;
        var rem = lab[name.len..];
        while (rem.len > 0 and (rem[0] == '-' or rem[0] == '_')) rem = rem[1..];
        if (rem.len == 0 or eqlCi(rem, "lang") or eqlCi(rem, "js")) return true;
    }
    return false;
}
fn inferEcoHost(results: *List(Res), name: []const u8) ?[]const u8 {
    if (name.len < 2) return null;
    var best_host: ?[]const u8 = null;
    var best_score: f32 = 0;
    for (results.items) |r| {
        var h = hostOf(r.url);
        if (!hostHasEcoName(h, name) or isLocalizedFirstLabel(h) or isCommunityHost(h)) continue;
        if (startsWithCi(h, "www.")) h = h[4..];
        var total: f32 = 0;
        for (results.items) |r2| {
            var h2 = hostOf(r2.url);
            if (startsWithCi(h2, "www.")) h2 = h2[4..];
            if (!eqlCi(h2, h)) continue;
            const docsish = startsWithCi(h2, "docs.") or indexOfCi(r2.url, "/docs/", 0) != null or indexOfCi(r2.url, "/documentation/", 0) != null;
            total += if (docsish) r2.score * 3.0 else r2.score;
        }
        if (total > best_score) {
            best_score = total;
            best_host = h;
        }
    }
    return best_host;
}
fn knownEcoHost(name0: []const u8) ?[]const u8 {
    var name = name0;
    if (name.len > 3 and (std.mem.endsWith(u8, name, ".js") or std.mem.endsWith(u8, name, ".ts"))) name = name[0 .. name.len - 3];
    const table = [_][2][]const u8{
        .{ "zig", "ziglang.org" },            .{ "go", "pkg.go.dev" },            .{ "golang", "pkg.go.dev" },
        .{ "rust", "docs.rs" },               .{ "python", "docs.python.org" },   .{ "typescript", "typescriptlang.org" },
        .{ "deno", "docs.deno.com" },         .{ "bun", "bun.sh" },               .{ "php", "php.net" },
        .{ "java", "dev.java" },              .{ "kotlin", "kotlinlang.org" },    .{ "scala", "scala-lang.org" },
        .{ "swift", "developer.apple.com" },  .{ "julia", "docs.julialang.org" }, .{ "lua", "lua.org" },
        .{ "perl", "perldoc.perl.org" },      .{ "ruby", "docs.ruby-lang.org" },  .{ "node", "nodejs.org" },
        .{ "nodejs", "nodejs.org" },          .{ "react", "react.dev" },          .{ "dotnet", "learn.microsoft.com" },
        .{ "csharp", "learn.microsoft.com" },
    };
    for (table) |e| {
        if (eqlCi(name, e[0])) return e[1];
    }
    return null;
}
fn hasVersionSegment(url: []const u8) bool {
    var it = std.mem.splitScalar(u8, url, '/');
    while (it.next()) |seg| {
        const s = trim(seg);
        var j: usize = 0;
        if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) j = 1;
        var digits_before = false;
        var k = j;
        while (k < s.len and s[k] >= '0' and s[k] <= '9') {
            digits_before = true;
            k += 1;
        }
        if (digits_before and k < s.len and s[k] == '.' and k + 1 < s.len and s[k + 1] >= '0' and s[k + 1] <= '9') return true;
    }
    return false;
}
fn extractVersion(query: []const u8) ?[]const u8 {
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
fn urlHasVersion(url: []const u8, v: []const u8) bool {
    const needles = [_][]const u8{ "/{s}/", "/v{s}/", "@{s}", "-{s}/", "-{s}-", "/{s}?", "/{s}#", "/{s}.", "-{s}." };
    for (needles) |tpl| {
        const cut = std.mem.indexOf(u8, tpl, "{s}") orelse continue;
        const n = std.fmt.allocPrint(g_alloc, "{s}{s}{s}", .{ tpl[0..cut], v, tpl[cut + 3 ..] }) catch continue;
        if (containsCi(url, n)) return true;
    }
    if (std.mem.endsWith(u8, url, v)) {
        const p = url.len - v.len;
        if (p == 0 or url[p - 1] == '/' or url[p - 1] == 'v' or url[p - 1] == '-' or url[p - 1] == '@') return true;
    }
    return false;
}
fn versionParts(s: []const u8) [3]u32 {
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
fn isLocalizedSubdomain(host: []const u8, eco: []const u8) bool {
    if (host.len <= eco.len + 1 or !std.mem.endsWith(u8, host, eco) or host[host.len - eco.len - 1] != '.') return false;
    return inList(&loc_codes, host[0 .. host.len - eco.len - 1]);
}
fn adjustDocsScores(results: *List(Res), query: []const u8, eco: ?[]const u8) void {
    const req_version = extractVersion(query);
    for (results.items) |*r| {
        const h = hostOf(r.url);
        if (containsCi(h, "docs.") or startsWithCi(h, "docs") or indexOfCi(r.url, "/docs/", 0) != null or indexOfCi(r.url, "/documentation/", 0) != null) r.score *= 1.6;
        if (req_version) |v| {
            if (urlHasVersion(r.url, v)) {
                r.score *= 3.0;
            } else {
                if (hasVersionSegment(r.url)) r.score *= 0.15;
                if (containsCi(r.url, "/latest/") or containsCi(r.url, "/stable/")) r.score *= 0.4;
            }
        } else {
            if (containsCi(r.url, "/latest/") or containsCi(r.url, "/stable/")) r.score *= 1.15;
            if (hasVersionSegment(r.url)) r.score *= 0.15;
        }
        const pfx = blk: {
            const after = if (std.mem.indexOf(u8, r.url, "://")) |p| r.url[p + 3 ..] else r.url;
            const slash = std.mem.indexOfScalar(u8, after, '/') orelse break :blk "";
            break :blk after[slash + 1 ..];
        };
        const seg_end = std.mem.indexOfScalar(u8, pfx, '/') orelse pfx.len;
        if (inList(&loc_codes, pfx[0..seg_end])) r.score *= 0.5;
        if (eco) |e| {
            if (isLocalizedSubdomain(h, e)) r.score *= 0.05;
            if (containsCi(h, e)) r.score *= 4.0;
        }
    }
}

fn splitPath(url: []const u8) [][]const u8 {
    const no_scheme = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    const slash = std.mem.indexOfScalar(u8, no_scheme, '/') orelse return &.{};
    var segs: List([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, no_scheme[slash + 1 ..], '/');
    while (it.next()) |s| {
        const t = trim(s);
        if (t.len > 0) segs.append(g_alloc, t) catch break;
    }
    return segs.items;
}
fn githubReadme(owner: []const u8, repo: []const u8) ?[]const u8 {
    const api = std.fmt.allocPrint(g_alloc, "https://api.github.com/repos/{s}/{s}", .{ owner, repo }) catch return null;
    var branch: []const u8 = "main";
    if ((getAccept(api, "application/vnd.github+json") catch null)) |f| {
        if (statusOk(f.status)) {
            if (jsonField(f.body, "default_branch")) |b| branch = b;
        }
    }
    for ([_][]const u8{ "README.md", "readme.md", "README.rst", "README.txt", "README" }) |name| {
        const raw = std.fmt.allocPrint(g_alloc, "https://raw.githubusercontent.com/{s}/{s}/{s}/{s}", .{ owner, repo, branch, name }) catch continue;
        const f = get(raw) catch continue;
        if (statusOk(f.status) and f.body.len > 10) return f.body;
    }
    return null;
}
fn githubFetch(url: []const u8) ?[]const u8 {
    if (!containsCi(hostOf(url), "github.com")) return null;
    const segs = splitPath(url);
    if (segs.len < 2) return null;
    const owner = segs[0];
    var repo = segs[1];
    if (std.mem.endsWith(u8, repo, ".git")) repo = repo[0 .. repo.len - 4];
    if (segs.len >= 4 and eqlCi(segs[2], "blob")) {
        const raw = std.fmt.allocPrint(g_alloc, "https://raw.githubusercontent.com/{s}/{s}/{s}", .{ owner, repo, joinFrom(segs, 3) }) catch return null;
        const f = get(raw) catch return null;
        if (statusOk(f.status)) return f.body;
        return null;
    }
    if (segs.len == 2) {
        if (githubReadme(owner, repo)) |readme| {
            const head = std.fmt.allocPrint(g_alloc, "# {s}/{s}\n\n", .{ owner, repo }) catch return readme;
            return std.mem.concat(g_alloc, u8, &.{ head, readme }) catch readme;
        }
    }
    return null;
}
fn segAfter(url: []const u8, marker: []const u8) ?[]const u8 {
    const segs = splitPath(url);
    if (segs.len < 2) return null;
    for (segs[0 .. segs.len - 1], 0..) |s, i| {
        if (!eqlCi(s, marker)) continue;
        var id = segs[i + 1];
        if (std.mem.indexOfAny(u8, id, "?#")) |cut| id = id[0..cut];
        return if (id.len > 0) id else null;
    }
    return null;
}
fn redditFetch(url: []const u8) ?[]const u8 {
    const h = hostOf(url);
    if (!containsCi(h, "reddit.com") and !eqlCi(h, "redd.it")) return null;
    const id = (segAfter(url, "comments") orelse blk: {
        const segs = splitPath(url);
        break :blk if (eqlCi(h, "redd.it") and segs.len > 0) segs[0] else null;
    }) orelse return null;
    const api = std.fmt.allocPrint(g_alloc, "https://arctic-shift.photon-reddit.com/api/posts/ids?ids={s}&fields=id,title,selftext,author,subreddit,num_comments", .{id}) catch return null;
    const pf = get(api) catch return null;
    if (!statusOk(pf.status)) return null;
    const title = jsonField(pf.body, "title") orelse return null;
    var out: List(u8) = .empty;
    out.appendSlice(g_alloc, "# ") catch return null;
    out.appendSlice(g_alloc, title) catch return null;
    const author = jsonField(pf.body, "author") orelse "";
    const sub = jsonField(pf.body, "subreddit") orelse "";
    if (author.len > 0 or sub.len > 0) {
        const meta = std.fmt.allocPrint(g_alloc, "\n\nby u/{s} in r/{s}\n", .{ author, sub }) catch "";
        out.appendSlice(g_alloc, meta) catch return null;
    }
    if (jsonField(pf.body, "selftext")) |self| {
        if (trim(self).len > 0) {
            out.appendSlice(g_alloc, "\n") catch return null;
            out.appendSlice(g_alloc, self) catch return null;
            out.append(g_alloc, '\n') catch return null;
        }
    }
    const tree_url = std.fmt.allocPrint(g_alloc, "https://arctic-shift.photon-reddit.com/api/comments/tree?link_id=t3_{s}&limit=500", .{id}) catch return out.items;
    if ((get(tree_url) catch null)) |cf| {
        if (statusOk(cf.status)) {
            var comments: List(u8) = .empty;
            var pos: usize = 0;
            var cauthor: []const u8 = "";
            var n: usize = 0;
            while (n < 100) {
                const a_rel = std.mem.indexOf(u8, cf.body[pos..], "\"author\":\"");
                const b_rel = std.mem.indexOf(u8, cf.body[pos..], "\"body\":\"");
                const bpos = (b_rel orelse break) + pos;
                if (a_rel) |ar| {
                    if (pos + ar < bpos) {
                        const r = jsonStringAt(cf.body, pos + ar + 10) catch break;
                        cauthor = r.val;
                        pos = r.end;
                        continue;
                    }
                }
                const r = jsonStringAt(cf.body, bpos + 8) catch break;
                const body_txt = trim(r.val);
                if (body_txt.len > 0 and !eqlCi(body_txt, "[deleted]") and !eqlCi(body_txt, "[removed]")) {
                    const line = std.fmt.allocPrint(g_alloc, "- {s}: {s}\n\n", .{ cauthor, r.val }) catch break;
                    comments.appendSlice(g_alloc, line) catch break;
                    n += 1;
                }
                pos = r.end;
            }
            if (comments.items.len > 0) {
                out.appendSlice(g_alloc, "\n## Comments\n\n") catch return out.items;
                out.appendSlice(g_alloc, comments.items) catch return out.items;
            }
        }
    }
    return if (out.items.len > 0) out.items else null;
}
fn xFetch(url: []const u8) ?[]const u8 {
    const h = hostOf(url);
    if (!containsCi(h, "x.com") and !containsCi(h, "twitter.com")) return null;
    const id = segAfter(url, "status") orelse return null;
    if (id.len < 5) return null;
    for (id) |c| {
        if (c < '0' or c > '9') return null;
    }
    const api = std.fmt.allocPrint(g_alloc, "https://cdn.syndication.twimg.com/tweet-result?id={s}&token=x", .{id}) catch return null;
    const f = get(api) catch return null;
    if (!statusOk(f.status)) return null;
    const text = jsonField(f.body, "text") orelse return null;
    var out: List(u8) = .empty;
    if (std.mem.indexOf(u8, f.body, "\"user\":{")) |ui| {
        const screen = jsonField(f.body[ui..], "screen_name") orelse "";
        const name = jsonField(f.body[ui..], "name") orelse "";
        if (screen.len > 0) {
            const head = std.fmt.allocPrint(g_alloc, "@{s} ({s})\n\n", .{ screen, name }) catch "";
            out.appendSlice(g_alloc, head) catch return null;
        }
    }
    out.appendSlice(g_alloc, text) catch return null;
    out.append(g_alloc, '\n') catch return null;
    return if (trim(out.items).len > 0) out.items else null;
}
fn joinFrom(segs: []const []const u8, from: usize) []const u8 {
    var out: List(u8) = .empty;
    for (segs[from..], 0..) |s, i| {
        if (i > 0) out.append(g_alloc, '/') catch return "";
        out.appendSlice(g_alloc, s) catch return "";
    }
    return out.items;
}

fn firstWord(s: []const u8) struct { word: []const u8, rest: []const u8 } {
    const t = trim(s);
    var i: usize = 0;
    while (i < t.len and t[i] != ' ' and t[i] != '\t') i += 1;
    return .{ .word = t[0..i], .rest = trim(t[i..]) };
}
fn secondWord(s: []const u8) ?struct { a: []const u8, b: []const u8, rest: []const u8 } {
    const fw = firstWord(s);
    if (fw.rest.len == 0) return null;
    const sw = firstWord(fw.rest);
    return .{ .a = fw.word, .b = sw.word, .rest = sw.rest };
}
fn urlishToken(s0: []const u8) []const u8 {
    var s = trim(s0);
    while (s.len > 0 and (s[0] == '"' or s[0] == '\'' or s[0] == '(' or s[0] == '<' or s[0] == '[')) s = s[1..];
    while (s.len > 0) {
        const c = s[s.len - 1];
        if (c == '"' or c == '\'' or c == ')' or c == '>' or c == ']' or c == '.' or c == ',' or c == ';') s = s[0 .. s.len - 1] else break;
    }
    return s;
}
fn fetchVerbUrl(s: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, s, " \t");
    var verb = false;
    while (it.next()) |tok| {
        const w = urlishToken(tok);
        if (!verb and (eqlCi(w, "fetch") or eqlCi(w, "get") or eqlCi(w, "open"))) {
            verb = true;
            continue;
        }
        if (verb and looksLikeUrl(w) and (startsWithCi(w, "http://") or startsWithCi(w, "https://") or startsWithCi(w, "www."))) return w;
    }
    return null;
}
fn looksLikeUrl(s0: []const u8) bool {
    const t = urlishToken(s0);
    if (t.len == 0 or std.mem.indexOfScalar(u8, t, ' ') != null or std.mem.indexOfScalar(u8, t, '\t') != null) return false;
    if (startsWithCi(t, "http://") or startsWithCi(t, "https://") or startsWithCi(t, "www.")) return true;
    const h = hostOf(t);
    const dot = std.mem.lastIndexOfScalar(u8, h, '.') orelse return false;
    if (dot == 0 or dot + 1 >= h.len) return false;
    var ext = h[dot + 1 ..];
    if (std.mem.indexOfScalar(u8, ext, ':')) |p| ext = ext[0..p];
    for (ext) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
    if (std.mem.indexOfScalar(u8, t, '/') == null and inList(&.{ "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "rb", "pl", "php", "sh", "bash", "c", "h", "cpp", "java", "html", "htm", "css", "scss", "json", "xml", "yml", "yaml", "toml", "md", "txt", "csv", "pdf", "png", "jpg", "jpeg", "gif", "svg", "webp", "zip", "tar", "gz", "exe", "dll", "wasm", "mp3", "mp4" }, ext)) return false;
    return isAlnum(t[0]);
}
fn withScheme(s: []const u8) []const u8 {
    if (startsWithCi(s, "http://") or startsWithCi(s, "https://")) return s;
    return std.fmt.allocPrint(g_alloc, "https://{s}", .{s}) catch s;
}

const usage =
    \\Commands (search & fetch are auto-detected):
    \\  qany <query>
    \\  qany <url>
    \\  qany docs <name> <query>
    \\  qany docs <name> <version> <query>
    \\  qany research <query>
    \\
    \\Explicit (optional):
    \\  qany search <query>
    \\  qany fetch <url>
    \\
;

fn byScore(_: void, a: Res, b: Res) bool {
    return a.score > b.score;
}

const Mode = enum { search, docs, research };

fn bySentScore(_: void, a: Sent, b: Sent) bool {
    return a.score > b.score;
}

fn upsertPerSource(list: *List(Sent), doc_res_idx: []const usize, s: Sent) !void {
    for (list.items) |*e| {
        if (doc_res_idx[e.doc] == doc_res_idx[s.doc]) {
            if (s.score > e.score) e.* = s;
            return;
        }
    }
    try list.append(g_alloc, s);
}

fn fetchParse(url: []const u8, extra: []const std.http.Header, parser: *const fn ([]const u8, *List(Res)) anyerror!void, results: *List(Res)) u32 {
    const f = (fetchH(url, extra) catch null) orelse return 0;
    if (statusOk(f.status)) parser(f.body, results) catch {};
    return @backingInt(f.status);
}
fn getParse(url: []const u8, parser: *const fn ([]const u8, *List(Res)) anyerror!void, results: *List(Res)) u32 {
    return fetchParse(url, &.{.{ .name = "Accept", .value = ACCEPT }}, parser, results);
}
fn runSearch(out: *std.Io.Writer.Allocating, query: []const u8, mode: Mode, eco_name: ?[]const u8) !bool {
    var results: List(Res) = .empty;
    {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://search.brave.com/search?q={s}&source=web", .{enc});
        _ = getParse(u, parseBrave, &results);
    }
    {
        const enc = try percentEncode(query, false);
        const before = results.items.len;
        const u = try std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc});
        const lite_200 = getParse(u, parseDDG, &results) == 200;
        if (lite_200 and results.items.len == before) {
            const u_html = try std.fmt.allocPrint(g_alloc, "https://html.duckduckgo.com/html/?q={s}", .{enc});
            _ = getParse(u_html, parseDDG, &results);
        }
        if (results.items.len == before or query.len > 60) {
            const short_terms = shortQueryTerms(query) catch &.{};
            if (short_terms.len > 0) {
                const short_q = std.mem.join(g_alloc, " ", short_terms) catch query;
                if (!std.mem.eql(u8, short_q, query)) {
                    const enc2 = percentEncode(short_q, false) catch query;
                    const u_short = std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc2}) catch query;
                    _ = getParse(u_short, parseDDG, &results);
                }
            }
        }
    }
    if (mode == .docs and extractVersion(query) == null and !containsCi(query, "documentation")) {
        const dq = try std.mem.concat(g_alloc, u8, &.{ query, " documentation" });
        const enc = try percentEncode(dq, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc});
        _ = getParse(u, parseDDG, &results);
    }
    {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://search.marginalia.nu/search?query={s}", .{enc});
        _ = getParse(u, parseMargHtml, &results);
    }
    if (g_marg_explicit) {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://api2.marginalia-search.com/search?query={s}&count=10", .{enc});
        _ = fetchParse(u, &.{ .{ .name = "API-Key", .value = g_marg_key }, .{ .name = "Accept", .value = "application/json" } }, parseMarginalia, &results);
    }
    if (mode != .docs) {
        var wiki_q: []const u8 = query;
        if (query.len > 60) {
            const st = shortQueryTerms(query) catch &.{};
            if (st.len > 0) wiki_q = std.mem.join(g_alloc, " ", st[0..@min(st.len, 3)]) catch query;
        }
        const enc = try percentEncode(wiki_q, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://en.wikipedia.org/w/api.php?action=query&generator=search&gsrsearch={s}&gsrlimit=5&prop=extracts&exintro=1&explaintext=1&format=json", .{enc});
        _ = getParse(u, parseWiki, &results);
    }
    const terms = if (query.len > 60) (shortQueryTerms(query) catch try queryTerms(query)) else try queryTerms(query);
    const need_digit = queryNeedsDigit(query);
    const current_val = maxYearIn(query) == 0 and (containsCi(query, "population") or containsCi(query, "price") or containsCi(query, "cost") or containsCi(query, "today") or containsCi(query, "current") or containsCi(query, "latest"));
    const min_hits: usize = blk: {
        const base: usize = if (terms.len < 2) 1 else @max(2, (terms.len + 1) / 2);
        const last_intent = terms.len > 0 and anyInList(terms[terms.len - 1 ..], &.{ "example", "examples", "syntax", "definition", "meaning", "code" });
        break :blk if ((need_digit or last_intent) and base > 2) base - 1 else base;
    };
    const why_how = blk: {
        const fwq = firstWord(trim(query)).word;
        if (eqlCi(fwq, "why") or eqlCi(fwq, "how")) break :blk true;
        break :blk query.len > 60 and (containsCi(query, " why ") or containsCi(query, " how do") or containsCi(query, " how to") or containsCi(query, " how can"));
    };
    const date_ask = blk: {
        const fwq = firstWord(trim(query));
        if (eqlCi(fwq.word, "when")) {
            const sw = firstWord(fwq.rest).word;
            if (inList(&.{ "was", "were", "did", "does", "is", "will", "can" }, sw)) break :blk true;
        }
        break :blk containsCi(query, "what year") or containsCi(query, "release date");
    };
    if (mode == .docs and eco_name != null) {
        const seed = inferEcoHost(&results, eco_name.?) orelse knownEcoHost(eco_name.?);
        if (seed) |host| {
            var have = false;
            for (results.items) |r| {
                if (!containsCi(hostOf(r.url), host)) continue;
                if (extractVersion(query)) |v| {
                    if (urlHasVersion(r.url, v)) {
                        have = true;
                        break;
                    }
                    continue;
                }
                if (extractVersion(r.url) != null) continue;
                for (terms) |t| {
                    if (t.len < 4 or eqlCi(t, eco_name.?)) continue;
                    if (containsCi(urlNoScheme(r.url), t) or containsCi(r.title, t)) {
                        have = true;
                        break;
                    }
                }
                if (have) break;
            }
            if (!have) {
                if (std.fmt.allocPrint(g_alloc, "site:{s} {s}", .{ host, query }) catch null) |q2| {
                    if (percentEncode(q2, false) catch null) |e2| {
                        if (std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{e2}) catch null) |uu| {
                            _ = getParse(uu, parseDDG, &results);
                        }
                    }
                }
            }
        }
    }
    const eco: ?[]const u8 = if (mode == .docs and eco_name != null) inferEcoHost(&results, eco_name.?) else null;
    var docs_ans: ?Sent = null;
    var docs_ans_url: []const u8 = "";
    if (mode == .docs and extractVersion(query) == null) {
        if (eco) |host| {
            for ([_][]const u8{ "/llms-full.txt", "/llms.txt" }) |path| {
                const u = std.fmt.allocPrint(g_alloc, "https://{s}{s}", .{ host, path }) catch continue;
                const f = get(u) catch continue;
                if (!statusOk(f.status) or f.body.len < 300) continue;
                const text = f.body[0..@min(f.body.len, 2_000_000)];
                if (bestSentences(text, terms, 2.0, min_hits, false, why_how, need_digit, 0, current_val, date_ask, .{ 0, 0, 0 })) |ds| {
                    if (ds.score > 2.5) {
                        docs_ans = ds;
                        docs_ans_url = u;
                        break;
                    }
                }
            }
        }
    }
    if (results.items.len == 0) {
        if (docs_ans) |d| {
            try out.writer.print("Docs, latest version, verbatim from {s}:\n{s}\n", .{ docs_ans_url, try collapseWs(d.text) });
            return true;
        }
        return false;
    }
    if (mode == .docs) adjustDocsScores(&results, query, eco);
    std.mem.sort(Res, results.items, {}, byScore);
    var eco_stale = false;
    if (mode == .docs) {
        if (eco) |e| {
            var tier0: List(Res) = .empty;
            var tier1: List(Res) = .empty;
            var tier2: List(Res) = .empty;
            var rest: List(Res) = .empty;
            var stale: List(Res) = .empty;
            const req_v = extractVersion(query);
            var max_ver = [_]u32{ 0, 0, 0 };
            var max_ver_all = [_]u32{ 0, 0, 0 };
            for (results.items) |r| {
                const rh0 = hostOf(r.url);
                const on_eco = ecoHostOk(rh0, e);
                for ([_][]const u8{ r.url, r.title, r.snippet }) |s| {
                    const vp = versionParts(s);
                    max_ver_all = verMax(max_ver_all, vp);
                    if (!on_eco) continue;
                    max_ver = verMax(max_ver, vp);
                }
            }
            if (req_v == null and (max_ver[0] != 0 or max_ver[1] != 0) and verOrd(max_ver, max_ver_all) == .lt) eco_stale = true;
            for (results.items) |r| {
                const rh = hostOf(r.url);
                var topical = false;
                if (eco_name) |en| {
                    for (terms) |t| {
                        if (t.len < 4 or eqlCi(t, en)) continue;
                        if (containsCi(urlNoScheme(r.url), t) or containsCi(r.title, t)) {
                            topical = true;
                            break;
                        }
                    }
                }
                if (!ecoHostOk(rh, e)) {
                    try rest.append(g_alloc, r);
                } else if (req_v) |v| {
                    if (urlHasVersion(r.url, v)) {
                        try tier0.append(g_alloc, r);
                    } else {
                        try tier2.append(g_alloc, r);
                    }
                } else if (extractVersion(r.url) == null and topical) {
                    try tier0.append(g_alloc, r);
                } else if (extractVersion(r.url) == null) {
                    try rest.append(g_alloc, r);
                } else if (!topical) {
                    try rest.append(g_alloc, r);
                } else {
                    const vp = versionParts(r.url);
                    const is_stale = (max_ver_all[0] != 0 or max_ver_all[1] != 0) and verOrd(vp, max_ver_all) == .lt;
                    if (is_stale) {
                        try stale.append(g_alloc, r);
                    } else {
                        try tier1.append(g_alloc, r);
                    }
                }
            }
            for (tier1.items, 0..) |rv, i| {
                var j = i;
                while (j > 0) : (j -= 1) {
                    const less = verOrd(versionParts(tier1.items[j - 1].url), versionParts(rv.url)) == .lt;
                    if (!less) break;
                    tier1.items[j] = tier1.items[j - 1];
                }
                tier1.items[j] = rv;
            }
            var front: List(Res) = .empty;
            try front.appendSlice(g_alloc, tier0.items);
            try front.appendSlice(g_alloc, tier1.items);
            try front.appendSlice(g_alloc, tier2.items);
            for (stale.items, 0..) |rv, i| {
                var j = i;
                while (j > 0) : (j -= 1) {
                    const less = verOrd(versionParts(stale.items[j - 1].url), versionParts(rv.url)) == .lt;
                    if (!less) break;
                    stale.items[j] = stale.items[j - 1];
                }
                stale.items[j] = rv;
            }
            if (front.items.len == 0 and stale.items.len > 0) {
                try front.appendSlice(g_alloc, stale.items);
                try front.appendSlice(g_alloc, rest.items);
                results.items = front.items;
            } else if (front.items.len > 0 or stale.items.len > 0) {
                try front.appendSlice(g_alloc, rest.items);
                try front.appendSlice(g_alloc, stale.items);
                results.items = front.items;
            }
        }
    }

    if (mode != .docs and terms.len >= 3) {
        var distinct: List([]const u8) = .empty;
        for (terms) |t| {
            if (t.len < 4 and !anyDigit(t)) continue;
            if (inList(&.{ "systematic", "review", "evidence", "study", "studies", "research", "analysis", "effect", "effects", "benefit", "benefits", "result", "results" }, t)) continue;
            try distinct.append(g_alloc, t);
        }
        if (distinct.items.len >= 2) {
            var kept: List(Res) = .empty;
            for (results.items) |r| {
                var title_ok = false;
                var snip_hits: usize = 0;
                for (distinct.items) |t| {
                    const stem_ok = t.len >= 6 and (containsCi(r.title, t[0..6]) or containsCi(r.url, t[0..6]) or containsCi(r.snippet, t[0..6]));
                    if (containsCi(r.title, t) or containsCi(r.url, t) or (t.len >= 6 and (containsCi(r.title, t[0..6]) or containsCi(r.url, t[0..6])))) title_ok = true;
                    if (containsCi(r.snippet, t) or stem_ok) snip_hits += 1;
                }
                if (title_ok or snip_hits >= 2) try kept.append(g_alloc, r);
            }
            if (kept.items.len > 0) {
                results.items = kept.items;
            } else if (distinct.items.len >= 3) {
                return false;
            }
        }
    }

    var recent_year: u32 = 0;
    var max_ver_pool = [_]u32{ 0, 0, 0 };
    for (results.items[0..@min(results.items.len, 8)]) |r| {
        recent_year = @max(recent_year, maxYearIn(r.title));
        recent_year = @max(recent_year, maxYearIn(r.url));
        recent_year = @max(recent_year, maxYearIn(r.snippet));
        for ([_][]const u8{ r.title, r.url, r.snippet }) |s| {
            const vp = versionParts(s);
            max_ver_pool = verMax(max_ver_pool, vp);
        }
    }
    var doc_texts: List([]const u8) = .empty;
    var doc_res_idx: List(usize) = .empty;
    var doc_is_snip: List(bool) = .empty;
    var seen_hosts: List([]const u8) = .empty;
    var fetched: usize = 0;
    const is_research = mode == .research;
    const eff_min_hits: usize = if (is_research and terms.len >= 2) @max(2, min_hits / 2) else if (is_research) @max(1, min_hits / 2) else min_hits;
    const fetch_cap: usize = if (is_research) 10 else 3;
    const host_cap: usize = if (is_research) 1 else 2;
    const pool = @min(results.items.len, if (is_research) @as(usize, 20) else @as(usize, 8));
    for (results.items[0..pool], 0..) |r, idx| {
        const h = hostOf(r.url);
        var same_host: usize = 0;
        for (seen_hosts.items) |sh| {
            if (eqlCi(sh, h)) same_host += 1;
        }
        var page_text: ?[]const u8 = null;
        if (fetched < fetch_cap and same_host < host_cap) {
            try seen_hosts.append(g_alloc, h);
            fetched += 1;
            if (fetchPageArchive(r.url, false)) |p| {
                if (p.text.len > 20) page_text = p.text;
            }
        }
        if (page_text) |t| {
            try doc_texts.append(g_alloc, t);
            try doc_res_idx.append(g_alloc, idx);
            try doc_is_snip.append(g_alloc, false);
        }
        if (r.snippet.len > 20) {
            try doc_texts.append(g_alloc, r.snippet);
            try doc_res_idx.append(g_alloc, idx);
            try doc_is_snip.append(g_alloc, true);
        }
    }
    var best: ?Sent = null;
    var second: ?Sent = null;
    var per_source: List(Sent) = .empty;
    var best_from_relaxed = false;
    for (0..2) |pass| {
        if (pass == 1 and (best != null or mode != .docs or eco_stale)) break;
        const docs_relaxed = pass == 1;
        for (doc_texts.items, 0..) |text, di| {
            const ridx = doc_res_idx.items[di];
            if (mode == .docs and !eco_stale and !docs_relaxed) {
                const src_url = results.items[ridx].url;
                const eco_ok = if (eco) |e| ecoHostOk(hostOf(src_url), e) else false;
                if (!eco_ok and !isDocsishUrl(src_url)) continue;
            }
            const rank_bonus: f32 = if (ridx < 5) @as(f32, @floatFromInt(5 - ridx)) * 0.4 else 0;
            const bonus = rank_bonus - (if (doc_is_snip.items[di]) @as(f32, 0.6) else 0);
            if (bestSentences(text, terms, bonus, eff_min_hits, doc_is_snip.items[di], why_how, need_digit, recent_year, current_val, date_ask, max_ver_pool)) |s0| {
                var s = s0;
                if (s.text.len < 55) continue;
                s.doc = di;
                const hits_ok = s.hits >= eff_min_hits or (terms.len == 2 and s.hits == 1 and s.pat) or (s.hits >= 1 and s.hits + 1 >= eff_min_hits and eff_min_hits <= 2 and s.spat) or (why_how and s.hits >= 1 and s.pat) or s.tail or s.won;
                const score_ok = if (is_research) s.score > 3.5 else s.score > 4.0;
                if (!score_ok or !hits_ok) continue;
                if (is_research) {
                    var ev_ok = true;
                    if (terms.len >= 3) {
                        const lt = terms[terms.len - 1];
                        const lt_digit = allDigits(lt);
                        const lt_intent = inList(&.{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost", "work", "works" }, lt);
                        if (!lt_digit and !lt_intent and termHit(s.text, lt) == null and !(lt.len >= 6 and containsCi(s.text, lt[0..6])) and fuzzyTermHit(s.text, lt) == null) ev_ok = false;
                    }
                    if (ev_ok) try upsertPerSource(&per_source, doc_res_idx.items, s);
                }
                if (best == null or s.score > best.?.score) {
                    if (best) |old| {
                        if (doc_res_idx.items[old.doc] != ridx) second = old;
                    }
                    best = s;
                    if (docs_relaxed) best_from_relaxed = true;
                } else if (second == null or (ridx != doc_res_idx.items[best.?.doc] and s.score > second.?.score)) {
                    second = s;
                }
            }
        }
    }

    if (docs_ans) |d| {
        try out.writer.print("Docs, latest version, verbatim from {s}:\n{s}\n\n", .{ docs_ans_url, try collapseWs(d.text) });
    } else if (is_research) {
        if (per_source.items.len > 0) {
            std.mem.sort(Sent, per_source.items, {}, bySentScore);
            try out.writer.print("Research evidence, verbatim per source:\n", .{});
            var printed: List([]const u8) = .empty;
            var shown_ev: usize = 0;
            for (per_source.items) |e| {
                if (shown_ev >= 6) break;
                const txt = try collapseWs(e.text);
                var dup = false;
                for (printed.items) |p| {
                    if (std.mem.eql(u8, p, txt)) dup = true;
                }
                if (dup) continue;
                try printed.append(g_alloc, txt);
                try out.writer.print("{s} [{d}]\n", .{ txt, doc_res_idx.items[e.doc] + 1 });
                shown_ev += 1;
            }
            if (shown_ev > 0) try out.writer.print("\n", .{});
        }
    } else if (best) |b| {
        const docs_ok = mode != .docs or eco == null or eco_stale or best_from_relaxed or isDocsishUrl(results.items[doc_res_idx.items[b.doc]].url) or ecoHostOk(hostOf(results.items[doc_res_idx.items[b.doc]].url), eco.?);
        const hits_ok = b.hits >= min_hits or (terms.len == 2 and b.hits == 1 and b.pat) or (b.hits >= 1 and b.hits + 1 >= min_hits and min_hits <= 2 and b.spat) or (why_how and b.hits >= 1 and b.pat) or b.tail or b.won;
        if (terms.len > 1 and b.score > 4.0 and hits_ok and docs_ok) {
            var toks: List([]const u8) = .empty;
            try salientTokens(b.text, terms, &toks);
            var support: usize = 0;
            if (toks.items.len >= 2) {
                var counted: List(usize) = .empty;
                for (doc_texts.items, 0..) |text, di| {
                    const ridx = doc_res_idx.items[di];
                    if (ridx == doc_res_idx.items[b.doc]) continue;
                    var already = false;
                    for (counted.items) |c| {
                        if (c == ridx) already = true;
                    }
                    if (already) continue;
                    var hits: usize = 0;
                    for (toks.items) |t| {
                        if (containsCi(text, t)) hits += 1;
                    }
                    if (hits >= @max(2, toks.items.len / 2)) {
                        support += 1;
                        try counted.append(g_alloc, ridx);
                    }
                }
            }
            if (support > 0) {
                try out.writer.print("Answer, verbatim (matching terms in {d} other source{s}):\n", .{ support, if (support == 1) "" else "s" });
            } else if (doc_res_idx.items[b.doc] == 0) {
                try out.writer.print("Answer, verbatim from the top source:\n", .{});
            } else {
                try out.writer.print("Answer, verbatim from source [{d}]:\n", .{doc_res_idx.items[b.doc] + 1});
            }
            try out.writer.print("{s} [{d}]\n", .{ try collapseWs(b.text), doc_res_idx.items[b.doc] + 1 });
            if (second) |s2| {
                if (s2.score > 4.0 and s2.hits >= min_hits and doc_res_idx.items[s2.doc] != doc_res_idx.items[b.doc] and sharedLongTokens(b.text, s2.text) >= 2) {
                    try out.writer.print("{s} [{d}]\n", .{ try collapseWs(s2.text), doc_res_idx.items[s2.doc] + 1 });
                }
            }
            try out.writer.print("\n", .{});
        }
    }
    const show = @min(results.items.len, if (is_research) @as(usize, 20) else @as(usize, 8));
    for (results.items[0..show], 0..) |r, i| {
        try out.writer.print("{d}. {s}: {s}\n", .{ i + 1, r.title, hostOf(r.url) });
        if (r.snippet.len > 0) try out.writer.print("   {s}\n", .{r.snippet});
        try out.writer.print("   {s}\n", .{r.url});
    }
    return true;
}

fn noResultsMsg(docs: bool) []const u8 {
    if (g_any_ok.load(.acquire)) return if (docs) "qany: no docs results found.\n" else "qany: no results found.\n";
    return if (docs) "qany: no docs results. All search sources unreachable or blocked\n" else "qany: no results. All search sources unreachable or blocked\n";
}
fn printFetchFail(out: *std.Io.Writer.Allocating, url: []const u8) !void {
    if (g_last_fetch_status >= 400) {
        try out.writer.print("qany: could not fetch {s} (HTTP {d})\n", .{ url, g_last_fetch_status });
    } else {
        try out.writer.print("qany: could not fetch {s}\n", .{url});
    }
}
fn isYoutube(url: []const u8) bool {
    const h = hostOf(url);
    return eqlCi(h, "youtube.com") or eqlCi(h, "www.youtube.com") or eqlCi(h, "m.youtube.com") or eqlCi(h, "youtu.be") or eqlCi(h, "www.youtu.be");
}
fn youtubeFetch(url: []const u8) ?[]const u8 {
    if (!isYoutube(url)) return null;
    const enc = percentEncode(url, false) catch return null;
    const u = std.fmt.allocPrint(g_alloc, "https://www.youtube.com/oembed?url={s}&format=json", .{enc}) catch return null;
    const f = get(u) catch return null;
    if (!statusOk(f.status)) return null;
    const title = jsonField(f.body, "title") orelse return null;
    if (jsonField(f.body, "author_name")) |a| {
        return std.fmt.allocPrint(g_alloc, "{s}\nby {s}", .{ title, a }) catch null;
    }
    return title;
}
fn runFetch(out: *std.Io.Writer.Allocating, url_raw: []const u8) !bool {
    const url = withScheme(urlishToken(url_raw));
    for ([_]*const fn ([]const u8) ?[]const u8{ githubFetch, redditFetch, xFetch, youtubeFetch }) |special| {
        if (special(url)) |text| {
            const shown = truncateWords(text, 20000);
            try out.writer.print("{s}\n", .{shown});
            if (shown.len < text.len) try out.writer.print("\n… [truncated]\n", .{});
            return true;
        }
    }
    if (isYoutube(url)) return false;
    const p = fetchPage(url) orelse return false;
    if (trim(p.text).len == 0) return false;
    if (p.title.len > 0) try out.writer.print("{s}\n\n", .{p.title});
    const shown = truncateCharsLines(p.text, 20000);
    try out.writer.print("{s}\n", .{shown});
    if (shown.len < p.text.len) try out.writer.print("\n… [truncated]\n", .{});
    return true;
}
fn truncateCharsLines(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    const cut = std.mem.lastIndexOfScalar(u8, text[0..max], '\n') orelse max;
    return text[0..cut];
}

fn maybeNotifyUpdate(init: std.process.Init) void {
    if (std.mem.eql(u8, BUILD_VERSION, "dev")) return;
    if (init.environ_map.get("CI") != null) return;
    if (init.environ_map.get("QANY_NO_UPDATE_CHECK")) |v| {
        if (v.len > 0 and !eqlCi(v, "0") and !eqlCi(v, "false")) return;
    }
    const io = init.io;
    if (!(std.Io.File.stderr().isTty(io) catch false)) return;

    const exe_path = std.process.executablePathAlloc(io, g_alloc) catch return;
    const now_s: i128 = @divTrunc(std.Io.Clock.now(.real, io).nanoseconds, 1_000_000_000);
    if (std.Io.Dir.openFileAbsolute(io, exe_path, .{})) |f| {
        defer f.close(io);
        if (f.stat(io)) |st| {
            const mt_s: i128 = @divTrunc(st.mtime.nanoseconds, 1_000_000_000);
            if (mt_s > 0 and mt_s <= now_s and now_s - mt_s < 86_400) return;
            f.setTimestampsNow(io) catch {};
        } else |_| {}
    } else |_| {}

    const rel = getAccept("https://api.github.com/repos/QexleOSS/qany/releases/latest", "application/vnd.github+json") catch return;
    if (!statusOk(rel.status)) return;
    const tag = jsonField(rel.body, "tag_name") orelse return;
    if (verOrd(versionParts(tag), versionParts(BUILD_VERSION)) != .gt) return;
    var ebuf: [256]u8 = undefined;
    var ew = std.Io.File.Writer.init(.stderr(), io, &ebuf);
    ew.interface.print("qany: {s} available. Update with npm i -g @qexle/qany@latest or by re-running install.sh/install.ps1\n", .{trim(tag)}) catch {};
    ew.interface.flush() catch {};
}

fn run(init: std.process.Init) !u8 {
    g_alloc = init.arena.allocator();
    const io = init.io;
    g_client = .{ .allocator = g_alloc, .io = io };
    if (init.environ_map.get("MARGINALIA_API_KEY")) |k| {
        if (k.len > 0) {
            g_marg_key = k;
            g_marg_explicit = true;
        }
    }
    maybeNotifyUpdate(init);

    var out = std.Io.Writer.Allocating.init(g_alloc);
    const all_args = try init.minimal.args.toSlice(g_alloc);
    const args = if (all_args.len > 0) all_args[1..] else all_args;
    var code: u8 = 0;
    if (args.len == 0) {
        try out.writer.print("{s}", .{usage});
    } else {
        const input = try std.mem.join(g_alloc, " ", args);
        var trimmed = trim(input);
        while (trimmed.len >= 2 and ((trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"') or (trimmed[0] == '\'' and trimmed[trimmed.len - 1] == '\''))) {
            trimmed = trim(trimmed[1 .. trimmed.len - 1]);
        }
        const fw = firstWord(trimmed);
        var handled = true;
        if (trimmed.len == 0) {
            try out.writer.print("qany: no query\n{s}", .{usage});
            code = 2;
        } else if (eqlCi(fw.word, "help") or eqlCi(fw.word, "-h") or eqlCi(fw.word, "--help") or eqlCi(fw.word, "-help")) {
            try out.writer.print("{s}", .{usage});
        } else if (eqlCi(trimmed, "version") or eqlCi(fw.word, "--version") or eqlCi(fw.word, "-version") or eqlCi(fw.word, "-v")) {
            try out.writer.print("qany {s}\n", .{BUILD_VERSION});
        } else if (trimmed[0] == '-' and trimmed.len > 1 and (std.ascii.isAlphabetic(trimmed[1]) or (trimmed[1] == '-' and trimmed.len > 2 and std.ascii.isAlphabetic(trimmed[2])))) {
            try out.writer.print("qany: unknown option {s}\n{s}", .{ fw.word, usage });
            code = 2;
        } else if (eqlCi(fw.word, "fetch") or eqlCi(fw.word, "get") or eqlCi(fw.word, "open")) blk: {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: fetch needs a URL\n{s}", .{usage});
                code = 2;
            } else {
                var url_tok: ?[]const u8 = null;
                var tok_it = std.mem.tokenizeAny(u8, fw.rest, " \t");
                while (tok_it.next()) |tok| {
                    const clean = urlishToken(tok);
                    if (looksLikeUrl(clean)) {
                        url_tok = clean;
                        break;
                    }
                }
                if (url_tok == null and std.mem.indexOfScalar(u8, fw.rest, ' ') == null) {
                    url_tok = urlishToken(fw.rest);
                }
                if (url_tok) |u| {
                    if (!try runFetch(&out, u)) {
                        try printFetchFail(&out, u);
                        code = 1;
                    }
                } else {
                    handled = false;
                    break :blk;
                }
            }
        } else if (eqlCi(fw.word, "search")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: search needs a query\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .search, null)) {
                try out.writer.print("{s}", .{noResultsMsg(false)});
                code = 1;
            }
        } else if (eqlCi(fw.word, "docs") or eqlCi(fw.word, "doc") or eqlCi(fw.word, "documentation")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: docs needs a topic, e.g. qany docs zig http client\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .docs, firstWord(fw.rest).word)) {
                try out.writer.print("{s}", .{noResultsMsg(true)});
                code = 1;
            }
        } else if (eqlCi(fw.word, "research")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: research needs a query\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .research, null)) {
                try out.writer.print("{s}", .{noResultsMsg(false)});
                code = 1;
            }
        } else if (looksLikeUrl(trimmed)) {
            if (!try runFetch(&out, trimmed)) {
                try printFetchFail(&out, trimmed);
                code = 1;
            }
        } else if (fetchVerbUrl(trimmed)) |u| {
            if (!try runFetch(&out, u)) {
                try printFetchFail(&out, u);
                code = 1;
            }
        } else if (secondWord(trimmed)) |sw| blk: {
            if (eqlCi(sw.b, "docs") or eqlCi(sw.b, "documentation")) {
                const q = try std.fmt.allocPrint(g_alloc, "{s} {s}", .{ sw.a, sw.rest });
                if (!try runSearch(&out, q, .docs, sw.a)) {
                    try out.writer.print("{s}", .{noResultsMsg(true)});
                    code = 1;
                }
            } else {
                handled = false;
                break :blk;
            }
        } else {
            handled = false;
        }
        if (!handled) {
            if (!try runSearch(&out, trimmed, .search, null)) {
                try out.writer.print("{s}", .{noResultsMsg(false)});
                code = 1;
            }
        }
    }

    var stdout_buf: [8192]u8 = undefined;
    var sw = std.Io.File.Writer.init(if (code != 0) .stderr() else .stdout(), io, &stdout_buf);
    try sw.interface.writeAll(out.written());
    try sw.interface.flush();
    return code;
}

pub fn main(init: std.process.Init) void {
    const code = run(init) catch |e| {
        std.debug.print("qany: {s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    std.process.exit(code);
}
