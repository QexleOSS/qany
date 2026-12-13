// Build: zig build-exe -O ReleaseFast main.zig -femit-bin=qany

const std = @import("std");
const Alloc = std.mem.Allocator;
const List = std.ArrayList;

// Candid declared UA: a browser UA with std's non-browser TLS fingerprint triggers 429s
// (verified live vs Wikipedia/Brave). Declared clients are welcomed.
const UA = "qany/1.0 (+personal CLI search; keyless web)";
const ACCEPT = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8";

// Process-lifetime globals: single-threaded CLI, keeps signatures tiny.
// shortcut: sequential sources (~1-3s). Parallel fetch needs per-thread Io
// semantics in Zig 0.17 that are a correctness risk; revisit if latency hurts,
// upgrade = one worker thread per source with its own ArenaAllocator+Client.
var g_alloc: Alloc = undefined;
var g_client: std.http.Client = undefined;
var g_marg_key: []const u8 = "";
var g_marg_explicit: bool = false; // api2 runs only with your own MARGINALIA_API_KEY. No bundled default: the shared "public" key quota-429s constantly, and keyless HTML search always runs.

const Res = struct {
    title: []const u8,
    url: []const u8,
    snippet: []const u8,
    key: []const u8, // normalized url for dedupe/fusion
    score: f32 = 0,
};

fn lower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}
fn eqlCi(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (lower(x) != lower(y)) return false;
    }
    return true;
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
fn collapseWs(s: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var last_space = true;
    for (s) |c| {
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            if (!last_space) {
                try out.append(g_alloc, ' ');
                last_space = true;
            }
        } else {
            try out.append(g_alloc, c);
            last_space = false;
        }
    }
    return trim(out.items);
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
    if (cp < 0x80) {
        try out.append(g_alloc, @intCast(cp));
    } else if (cp < 0x800) {
        try out.append(g_alloc, @intCast(0xC0 | (cp >> 6)));
        try out.append(g_alloc, @intCast(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        try out.append(g_alloc, @intCast(0xE0 | (cp >> 12)));
        try out.append(g_alloc, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(g_alloc, @intCast(0x80 | (cp & 0x3F)));
    } else {
        try out.append(g_alloc, @intCast(0xF0 | (cp >> 18)));
        try out.append(g_alloc, @intCast(0x80 | ((cp >> 12) & 0x3F)));
        try out.append(g_alloc, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(g_alloc, @intCast(0x80 | (cp & 0x3F)));
    }
}
fn hexVal(c: u8) ?u32 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}
// Parse a JSON string starting right after its opening quote. Returns value + end index (after closing quote).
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
// Common named HTML entities beyond amp/lt/gt/quot/apos/nbsp (handled inline):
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
            // '>' inside a quoted attribute does not end the tag (Wikipedia data-mw JSON would leak as content).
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
            } else if (!closing and !self_closing and blk: {
                // Language-menu/TOC blocks are junk lines inside good content regions.
                const chunk = html[i .. i + gt + 1];
                // infobox/hatnote/thumbcaption fact boxes would swamp the lead paragraph.
                for ([_][]const u8{ "p-lang", "interlanguage", "language-selector", "vector-toc", "id=\"toc\"", "infobox", "hatnote", "thumbcaption" }) |p| {
                    if (containsCi(chunk, p)) break :blk true;
                }
                break :blk false;
            }) {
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
            if (out.items.len > 0 and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '\n') try out.append(g_alloc, ' ');
            i += 1;
            continue;
        }
        if (c == '\n') {
            // Raw source newlines are formatting, not structure: collapse to a
            // space so '\n' in the output means a block boundary (keeps <pre>).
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
// Prefer <main>, else a lone <article>, else whole body. shortcut: no density
// scoring; nav/header/footer/script removal + block lines carries most pages.
fn bodyToText(body: []const u8) ![]const u8 {
    var region = body;
    if (indexOfCi(body, "id=\"mw-content-text\"", 0)) |m| {
        // Wikipedia article lives in #mw-content-text; <main> wraps menus that swamp fetch output.
        // Anchor on the id attribute: a bare search first hits TOC mentions.
        const start = (std.mem.indexOfScalar(u8, body[m..], '>') orelse 0) + m + 1;
        const end = indexOfCi(body, "printfooter", m) orelse @min(body.len, m + 800_000);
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
    return try stripCitations(try htmlToText(region));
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
// shortcut: no timeout knob exists on std.http.Client.FetchOptions in 0.17;
// a hung origin stalls until TCP gives up. Revisit if std exposes one.
fn get(url: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = ACCEPT }});
}
fn getAccept(url: []const u8, accept: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = accept }});
}
fn fetchH(url: []const u8, extra: []const std.http.Header) !Fetched {
    var aw = std.Io.Writer.Allocating.init(g_alloc);
    const r = try g_client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
        .headers = .{ .user_agent = .{ .override = UA } },
        .extra_headers = extra,
    });
    return .{ .status = r.status, .body = aw.written() };
}
fn resolveRedirect(url: []const u8) ?[]const u8 {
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

const Page = struct { title: []const u8, text: []const u8 };
// shortcut: no robots.txt check/per-host rate limiting (single interactive
// CLI request at a time, honest UA); revisit if used as a crawler.
fn fetchPage(url: []const u8) ?Page {
    return fetchPageArchive(url, true);
}
fn fetchPageArchive(url: []const u8, allow_archive: bool) ?Page {
    var body: ?[]const u8 = null;
    if ((get(url) catch null)) |f| {
        if (statusOk(f.status) and f.body.len > 0) body = f.body;
    }
    if (body == null and allow_archive) {
        const enc = percentEncode(url, false) catch return null;
        const avail_url = std.fmt.allocPrint(g_alloc, "https://archive.org/wayback/available?url={s}", .{enc}) catch return null;
        const av = get(avail_url) catch return null;
        if (!statusOk(av.status)) return null;
        const ts = jsonField(av.body, "timestamp") orelse return null;
        const snap = std.fmt.allocPrint(g_alloc, "https://web.archive.org/web/{s}id_/{s}", .{ ts, url }) catch return null;
        const f = get(snap) catch return null;
        if (statusOk(f.status) and f.body.len > 0) body = f.body;
    }
    const b = body orelse return null;
    const head = b[0..@min(b.len, 4096)];
    if (containsCi(head, "<html") or containsCi(head, "<!doctype") or containsCi(head, "<body")) {
        return .{ .title = titleOf(b) catch "", .text = bodyToText(b) catch return null };
    }
    return .{ .title = "", .text = b };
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
    // ignore_unknown_fields is mandatory in 0.17: the default parser rejects
    // extra metadata fields with error.UnknownField.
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
    // lite + html share uddg redirect anchors; first anchor per URL carries
    // the title, a result-snippet/result__snippet sits right after it.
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
    // search.marginalia.nu results: <h2><a href="https://…">title</a></h2>,
    // snippet in the first <p> after the title anchor (SVG favicon noise
    // sits between results, so anchor on h2, not on the snippet).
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
        // Real result anchors carry rel="noopener noreferrer"; help/footer
        // h2s on zero-result pages link out without it. Require it, and
        // never emit Marginalia's own host as a "result".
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

const stopwords = [_][]const u8{ "a", "an", "the", "of", "how", "what", "where", "when", "why", "who", "did", "does", "do", "is", "are", "was", "were", "to", "in", "on", "for", "from", "with", "and", "or", "be", "been", "it", "its", "this", "that", "can", "i", "you", "me", "my", "about", "tell", "give", "please", "search", "find", "at", "by", "up", "we", "us", "vs", "no", "am", "as", "if", "so" };
fn isStop(w: []const u8) bool {
    for (stopwords) |s| {
        if (eqlCi(s, w)) return true;
    }
    return false;
}
fn queryTerms(query: []const u8) ![][]const u8 {
    return queryTermsMax(query, 8);
}
fn queryTermsMax(query: []const u8, max_terms: usize) ![][]const u8 {
    var terms: List([]const u8) = .empty;
    var i: usize = 0;
    while (i < query.len and terms.items.len < max_terms) {
        while (i < query.len and !isAlnum(query[i]) and query[i] != '\'' and query[i] != '-') i += 1;
        const start = i;
        while (i < query.len and (isAlnum(query[i]) or query[i] == '\'' or query[i] == '-')) i += 1;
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
    const generic = [_][]const u8{ "would", "could", "should", "shall", "will", "one", "make", "makes", "made", "get", "gets", "got", "use", "uses", "using", "used", "want", "wants", "need", "needs", "know", "like", "way", "thing", "things", "doesnt", "dont", "cant", "wont", "isnt", "arent", "really", "just", "much", "many", "also", "via", "per", "keep", "keeps", "getting", "even", "still", "already", "after", "before", "fix", "explain", "help" };
    var out: List([]const u8) = .empty;
    // Scan past the first 8 tokens: in a long LLM-style question the salient
    // terms ("pip install") sit after filler ("keep getting ... even after
    // pip install"), and the old 8-term cap never reached them.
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
const Sent = struct { score: f32, text: []const u8, doc: usize, hits: usize = 0, pat: bool = false };
// First occurrence of needle at a word boundary (start must not be preceded
// by an alphanumeric): "wrote" must not hit inside "rewrote".
fn termHit(hay: []const u8, needle: []const u8) ?usize {
    var pos: usize = 0;
    while (indexOfCi(hay, needle, pos)) |m| {
        const end_ok = m + needle.len >= hay.len or !isAlnum(hay[m + needle.len]);
        if ((m == 0 or !isAlnum(hay[m - 1])) and end_ok) return m;
        pos = m + 1;
    }
    return null;
}
fn queryNeedsDigit(query: []const u8) bool {
    // How-much/how-tall/when/price questions need a sentence carrying a number;
    // a term-dense sentence without one displaced the numeric answer in live tests.
    for ([_][]const u8{ "how much", "how tall", "how high", "how many", "how old", "how far", "how long", "how heavy", "how fast", "how big", "price", "cost", "what year", "release date", "population" }) |p| {
        if (containsCi(query, p)) return true;
    }
    // Bare "when" anywhere ("...starting when I run...") is not a
    // when-question; only a leading When asks for a date.
    const t = trim(query);
    var wi: usize = 0;
    while (wi < t.len and t[wi] != ' ' and t[wi] != '\t') wi += 1;
    if (eqlCi(t[0..wi], "when")) return true;
    return false;
}
fn maxYearIn(text: []const u8) u32 {
    var best: u32 = 0;
    var i: usize = 0;
    while (i + 4 <= text.len) {
        const c = text[i];
        if (c >= '0' and c <= '9') {
            var j = i;
            while (j < text.len and text[j] >= '0' and text[j] <= '9') j += 1;
            if (j - i == 4) {
                const y = std.fmt.parseInt(u32, text[i..j], 10) catch 0;
                if (y >= 1900 and y <= 2099 and y > best) best = y;
            }
            i = j;
        } else i += 1;
    }
    return best;
}
fn minYearIn(text: []const u8) u32 {
    var best: u32 = 0;
    var i: usize = 0;
    while (i + 4 <= text.len) {
        const c = text[i];
        if (c >= '0' and c <= '9') {
            var j = i;
            while (j < text.len and text[j] >= '0' and text[j] <= '9') j += 1;
            if (j - i == 4) {
                const y = std.fmt.parseInt(u32, text[i..j], 10) catch 0;
                if (y >= 1900 and y <= 2099 and (best == 0 or y < best)) best = y;
            }
            i = j;
        } else i += 1;
    }
    return best;
}
fn bestSentences(text: []const u8, terms: []const []const u8, doc_bonus: f32, min_hits_req: usize, is_snip: bool, why_how: bool, need_digit: bool, recent_year: u32, current_val: bool) ?Sent {
    var best: ?Sent = null;
    var start: usize = 0;
    var sidx: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        // Newline ends a block: discard the unterminated fragment instead of merging it into the next sentence.
        if (c == '\n') {
            start = i + 1;
            i += 1;
            continue;
        }
        if ((c == '.' or c == '!' or c == '?') and (i + 1 >= text.len or text[i + 1] == ' ' or text[i + 1] == '\n')) {
            const cand = trim(text[start .. i + 1]);
            // Score on the full span (headings carry terms); display the tail line only if it matches itself.
            var disp = cand;
            if (std.mem.lastIndexOfScalar(u8, cand, '\n')) |nl| {
                const tail = trim(cand[nl + 1 ..]);
                if (tail.len >= 35) disp = tail;
            }
            if (disp.len < cand.len) {
                var tail_hit = false;
                for (terms) |t| {
                    if (containsCi(disp, t) or (t.len >= 6 and containsCi(disp, t[0..6]))) tail_hit = true;
                }
                if (!tail_hit) disp = cand;
            }
            const len = i + 1 - start;
            if (len >= 35 and len <= 420) {
                var score: f32 = doc_bonus;
                var hits: usize = 0;
                var first_hit: usize = std.math.maxInt(usize);
                var last_hit: usize = 0;
                var last_term_ok = false;
                var counted_pos: [16]usize = undefined;
                var counted_n: usize = 0;
                for (terms, 0..) |t, ti| {
                    // Stem suffix must look like an inflection: a bare 6-char prefix would match "origin" inside "originally".
                    var hp = termHit(cand, t);
                    if (hp == null and t.len >= 3) {
                        // termHit demands a word end, so scan raw and validate the suffix after the prefix.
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
                                var ok = false;
                                for ([_][]const u8{ "", "s", "es", "d", "ed", "ing", "ion", "ions", "ate", "ated", "ates", "ating", "er", "ers", "est", "ly", "ness", "ment", "ments", "ity", "y", "ies" }) |suf| {
                                    if (eqlCi(suffix, suf)) ok = true;
                                }
                                if (ok) {
                                    hp = p;
                                    break;
                                }
                                pos2 = p + 1;
                            }
                        }
                    }
                    if (hp == null) {
                        // shortcut: tiny synonym set; extend only with live-test evidence.
                        for ([_][2][]const u8{ .{ "tallest", "highest" }, .{ "largest", "biggest" }, .{ "price", "cost" }, .{ "fastest", "quickest" }, .{ "written", "wrote" }, .{ "forgotten", "forgot" }, .{ "yazidis", "yezidis" }, .{ "won", "defeated" }, .{ "won", "beat" }, .{ "released", "launched" } }) |pair| {
                            if (eqlCi(t, pair[0])) hp = termHit(cand, pair[1]);
                            if (eqlCi(t, pair[1])) hp = termHit(cand, pair[0]);
                            if (hp != null) break;
                        }
                    }
                    if (hp) |p| {
                        var dup_pos = false;
                        for (counted_pos[0..counted_n]) |cp| {
                            if (cp == p) dup_pos = true;
                        }
                        if (!dup_pos) {
                            if (counted_n < counted_pos.len) {
                                counted_pos[counted_n] = p;
                                counted_n += 1;
                            }
                            score += 2.0;
                            hits += 1;
                        }
                        if (ti + 1 == terms.len) last_term_ok = true;
                        if (p < first_hit) first_hit = p;
                        if (p > last_hit) last_hit = p;
                    }
                }
                if (hits >= 2 and last_hit - first_hit < 120) score += 2.0;
                // No verb whitelist: it rejected good sentences. The gates below carry fragment rejection.
                var boilerplate = false;
                for ([_][]const u8{ "view source", "jump to content", "printable version", "page information", "what links here", "related changes", "min read", "add us on", "subscribe", "cookie", "retrieved from", "↑", "click above", "click here", "watch this video", "common question travelers ask", "most common question", "annoying when", "never any fun", "luckily", "thankfully", "wikimedia commons has media", "has media related to" }) |bp| {
                    if (containsCi(disp, bp)) boilerplate = true;
                }
                // Code spans and headings can be term-dense without being prose answers.
                for ([_][]const u8{ "//", "->", "{", "}" }) |bp| {
                    if (std.mem.indexOf(u8, cand, bp) != null) boilerplate = true;
                }
                {
                    var toks: usize = 0;
                    var caps: usize = 0;
                    var ti2: usize = 0;
                    while (ti2 < cand.len) {
                        while (ti2 < cand.len and !isAlnum(cand[ti2])) ti2 += 1;
                        const ts2 = ti2;
                        while (ti2 < cand.len and isAlnum(cand[ti2])) ti2 += 1;
                        if (ti2 - ts2 >= 3 and std.ascii.isAlphabetic(cand[ts2])) {
                            toks += 1;
                            if (cand[ts2] >= 'A' and cand[ts2] <= 'Z') caps += 1;
                        }
                    }
                    if (toks >= 4 and caps * 2 >= toks) {
                        // ...unless a finite auxiliary shows a real sentence with a heading merged in.
                        var has_aux = false;
                        var ti3: usize = 0;
                        while (ti3 < cand.len) {
                            while (ti3 < cand.len and !isAlnum(cand[ti3])) ti3 += 1;
                            const ts3 = ti3;
                            while (ti3 < cand.len and isAlnum(cand[ti3])) ti3 += 1;
                            const w = cand[ts3..ti3];
                            for ([_][]const u8{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would" }) |aux| {
                                if (eqlCi(w, aux)) has_aux = true;
                            }
                        }
                        if (!has_aux) {
                            // A numeric answer in title case is prose, not a heading.
                            var has_num = false;
                            var ni: usize = 0;
                            while (ni + 1 < cand.len) : (ni += 1) {
                                if (cand[ni] >= '0' and cand[ni] <= '9' and cand[ni + 1] >= '0' and cand[ni + 1] <= '9') has_num = true;
                            }
                            if (!has_num) boilerplate = true;
                        }
                    }
                }
                for ([_][]const u8{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial", "In this guide", "This guide ", "In this post", "This post ", "We compare ", "We look at ", "We have written ", "We explain ", "Here are ", "Here is ", "Shows " }) |ms| {
                    if (startsWithCi(disp, ms)) boilerplate = true;
                }
                {
                    var di2: usize = 0;
                    while (di2 < disp.len and !isAlnum(disp[di2])) di2 += 1;
                    if (di2 < disp.len and disp[di2] >= 'a' and disp[di2] <= 'z') {
                        // ...unless the token is camelCase (useState, iPhone).
                        var has_upper = false;
                        var ti5 = di2;
                        while (ti5 < disp.len and isAlnum(disp[ti5])) : (ti5 += 1) {
                            if (disp[ti5] >= 'A' and disp[ti5] <= 'Z') has_upper = true;
                        }
                        if (!has_upper) boilerplate = true;
                    }
                    if (disp.len > 0 and disp[0] == '"') boilerplate = true;
                }
                const is_question = std.mem.indexOfScalar(u8, cand, '?') != null;
                var pat_found = false;
                const pats = [_][]const u8{ " is a ", " is an ", " is the ", " refers to", " defined as", " known as", " originated", " founded", " written by" };
                for (pats) |p| {
                    if (containsCi(cand, p)) pat_found = true;
                }
                var causal_found = false;
                for ([_][]const u8{ " occurs when", " because ", " due to ", " caused by", " install", " missing", " leads to" }) |cm| {
                    if (containsCi(cand, cm)) causal_found = true;
                }
                // Runner-up phrasing must never answer a superlative query.
                var sup_neg = false;
                {
                    const sups = [_][]const u8{ "tallest", "highest", "largest", "biggest", "fastest", "longest", "deepest", "oldest", "richest", "strongest" };
                    var has_sup = false;
                    for (terms) |t| {
                        for (sups) |w| {
                            if (eqlCi(t, w)) has_sup = true;
                        }
                    }
                    if (has_sup) {
                        for (sups) |w| {
                            var buf1: [32]u8 = undefined;
                            var buf2: [32]u8 = undefined;
                            const p1 = std.fmt.bufPrint(&buf1, "second-{s}", .{w}) catch continue;
                            const p2 = std.fmt.bufPrint(&buf2, "second {s}", .{w}) catch continue;
                            if (containsCi(cand, p1) or containsCi(cand, p2)) sup_neg = true;
                        }
                    }
                }
                // Caveats naming a different measure are not the above-sea-level answer.
                if (!sup_neg) {
                    var has_sup2 = false;
                    for (terms) |t| {
                        for ([_][]const u8{ "tallest", "highest", "largest", "biggest", "fastest", "longest", "deepest", "oldest" }) |w| {
                            if (eqlCi(t, w)) has_sup2 = true;
                        }
                    }
                    if (has_sup2) {
                        for ([_][]const u8{ "ocean floor", "measured from its base", "from its base", "base to peak", "sea floor" }) |p| {
                            if (containsCi(cand, p)) sup_neg = true;
                        }
                    }
                }
                // Reaching a final is not winning it.
                var reach_neg = false;
                {
                    var want_won_final = false;
                    var has_won = false;
                    var has_final = false;
                    for (terms) |t| {
                        if (eqlCi(t, "won") or eqlCi(t, "win") or eqlCi(t, "wins")) has_won = true;
                        if (eqlCi(t, "final")) has_final = true;
                    }
                    want_won_final = has_won and has_final;
                    if (want_won_final and containsCi(cand, "to reach") and containsCi(cand, "final")) reach_neg = true;
                    var has_recent = false;
                    for (terms) |t| {
                        if (eqlCi(t, "recent") or eqlCi(t, "latest") or eqlCi(t, "current")) has_recent = true;
                    }
                    if (want_won_final and has_recent and (containsCi(cand, "had won") or containsCi(cand, "once before") or containsCi(cand, "previous"))) reach_neg = true;
                    // A stale page can claim "most recent" for an old edition; its year betrays it.
                    if (want_won_final and has_recent and recent_year > 0) {
                        const cy = maxYearIn(cand);
                        if (cy > 0 and cy < recent_year) reach_neg = true;
                    }
                    // Trivia from the final page hits the terms without naming a winner.
                    if (want_won_final) {
                        var has_win_token = false;
                        for ([_][]const u8{ " won ", " won.", " win ", " win.", " wins ", "'s win", " beat ", " beaten ", " defeated ", " defeating", " beating", "winning", "victory", "winner" }) |w| {
                            if (containsCi(cand, w)) has_win_token = true;
                        }
                        if (!has_win_token) reach_neg = true;
                    }
                }
                // Current-value asks: old-year or multi-decade sentences are history, not the current value.
                var stale_neg = false;
                if (current_val) {
                    const cy_hi = maxYearIn(cand);
                    const cy_lo = minYearIn(cand);
                    if (cy_hi > 0 and recent_year > cy_hi + 2) stale_neg = true;
                    if (cy_lo > 0 and cy_hi > cy_lo + 10) stale_neg = true;
                }
                var diff_ok = true;
                {
                    var is_diff = false;
                    for (terms) |t| {
                        if (eqlCi(t, "difference") or eqlCi(t, "differences") or eqlCi(t, "compare") or eqlCi(t, "comparison") or eqlCi(t, "differ")) is_diff = true;
                    }
                    if (is_diff) {
                        diff_ok = false;
                        for ([_][]const u8{ "whereas", "while", "unlike", "however", "contrast", "on the other hand" }) |p| {
                            if (containsCi(cand, p)) diff_ok = true;
                        }
                    }
                }
                // 1-of-2-term hits qualify only with a definitional or causal pattern.
                // Last-term gate: missing the final salient term answers a broader question.
                var cand_has_digit = false;
                for (cand) |ch| {
                    if (ch >= '0' and ch <= '9') cand_has_digit = true;
                }
                // The digit must be an answer value, not a query echo.
                var digit_ok = false;
                {
                    var ti4: usize = 0;
                    while (ti4 < cand.len) {
                        while (ti4 < cand.len and !isAlnum(cand[ti4])) ti4 += 1;
                        const ts4 = ti4;
                        while (ti4 < cand.len and isAlnum(cand[ti4])) ti4 += 1;
                        const tok = cand[ts4..ti4];
                        var tok_digit = false;
                        for (tok) |ch| {
                            if (ch >= '0' and ch <= '9') tok_digit = true;
                        }
                        if (!tok_digit or tok.len < 2) continue;
                        var is_term = false;
                        for (terms) |t| {
                            if (eqlCi(t, tok)) is_term = true;
                        }
                        if (!is_term) digit_ok = true;
                    }
                }
                // Long queries: the last term is often incidental; the hit floor guards quality.
                if (terms.len >= 7 and hits >= min_hits_req) last_term_ok = true;
                // Measurement words are intent, not topic: the answer gives a number, not the word "tall".
                if (!last_term_ok and need_digit and cand_has_digit and terms.len > 0) {
                    const lt = terms[terms.len - 1];
                    for ([_][]const u8{ "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }) |mw| {
                        if (eqlCi(lt, mw)) last_term_ok = true;
                    }
                }
                if (hits > 0 and last_term_ok and diff_ok and !sup_neg and !reach_neg and !stale_neg and (!need_digit or digit_ok) and (hits >= min_hits_req or (terms.len == 2 and hits == 1 and pat_found) or (terms.len == 2 and hits == 1 and causal_found)) and !boilerplate and !is_question) {
                    const has_digit = cand_has_digit;
                    if (has_digit) score += 1.5;
                    if (pat_found) score += 2.0;
                    {
                        var ti: usize = 0;
                        while (ti < disp.len and !isAlnum(disp[ti])) ti += 1;
                        const ts = ti;
                        while (ti < disp.len and isAlnum(disp[ti])) ti += 1;
                        const first_tok = disp[ts..ti];
                        // First term only: any-term matching rewarded the inverted phrasing.
                        if (terms.len > 0 and eqlCi(first_tok, terms[0])) score += 3.0;
                    }
                    // Causal bonus for why/how queries only, and only multi-term (it hijacked definitional ones).
                    if (causal_found and why_how and terms.len >= 2) score += 5.0;
                    for ([_][]const u8{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial" }) |ms| {
                        if (startsWithCi(disp, ms)) score -= 3.0;
                    }
                    // Question-containing snippets are usually forum posts restating the problem.
                    if (is_snip and std.mem.indexOfScalar(u8, text, '?') != null) score -= 3.0;
                    // Pronoun-initial sentences print without their subject: demote, do not ban.
                    for ([_][]const u8{ "He ", "She ", "They ", "This " }) |pr| {
                        if (startsWithCi(disp, pr)) score -= 2.5;
                    }
                    score -= @as(f32, @floatFromInt(cand.len)) / 60.0;
                    if (cand.len > 320) score -= 3.0 else if (cand.len > 220) score -= 1.5;
                    // Lead-position bonus is meaningless in snippets (all start at ~0); fetched pages only.
                    if (!is_snip) {
                        if (start < 300) score += 3.0 else if (start < 1200) score += 1.0;
                    }
                    if (best == null or score > best.?.score) best = .{ .score = score, .text = disp, .doc = 0, .hits = hits, .pat = pat_found or causal_found };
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
    while (i < sentence.len) {
        while (i < sentence.len and !isAlnum(sentence[i])) i += 1;
        const start = i;
        while (i < sentence.len and isAlnum(sentence[i])) i += 1;
        const w = sentence[start..i];
        if (w.len < 2) continue;
        var has_digit = false;
        for (w) |c| {
            if (c >= '0' and c <= '9') has_digit = true;
        }
        var in_terms = false;
        for (terms) |t| {
            if (eqlCi(t, w)) in_terms = true;
        }
        if (has_digit or (w.len >= 5 and !in_terms and !isStop(w))) {
            var dup = false;
            for (out.items) |o| {
                if (eqlCi(o, w)) dup = true;
            }
            if (!dup) try out.append(g_alloc, w);
        }
    }
}

// Count distinct long (>=4, non-stop) tokens of `a` that also occur in `b`.
fn sharedLongTokens(a: []const u8, b: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < a.len) {
        while (i < a.len and !isAlnum(a[i])) i += 1;
        const start = i;
        while (i < a.len and isAlnum(a[i])) i += 1;
        const w = a[start..i];
        if (w.len < 4 or isStop(w)) continue;
        var dup = false;
        var j: usize = 0;
        while (j < start) {
            while (j < a.len and !isAlnum(a[j])) j += 1;
            const s2 = j;
            while (j < a.len and isAlnum(a[j])) j += 1;
            if (eqlCi(a[s2..j], w)) dup = true;
            if (j >= start) break;
        }
        if (dup) continue;
        var k: usize = 0;
        while (k < b.len) {
            while (k < b.len and !isAlnum(b[k])) k += 1;
            const s3 = k;
            while (k < b.len and isAlnum(b[k])) k += 1;
            if (eqlCi(b[s3..k], w)) {
                count += 1;
                break;
            }
        }
    }
    return count;
}

const eco_map = [_][2][]const u8{
    .{ "zig", "ziglang.org" },              .{ "python", "docs.python.org" },          .{ "rust", "doc.rust-lang.org" },
    .{ "golang", "go.dev" },                .{ "go", "go.dev" },                       .{ "typescript", "typescriptlang.org" },
    .{ "fastapi", "fastapi.tiangolo.com" }, .{ "django", "docs.djangoproject.com" },   .{ "react", "react.dev" },
    .{ "nodejs", "nodejs.org" },            .{ "node", "nodejs.org" },                 .{ "mdn", "developer.mozilla.org" },
    .{ "java", "docs.oracle.com" },         .{ "cpp", "cppreference.com" },            .{ "linux", "man7.org" },
    .{ "nextjs", "nextjs.org" },            .{ "vue", "vuejs.org" },                   .{ "angular", "angular.dev" },
    .{ "svelte", "svelte.dev" },            .{ "flask", "flask.palletsprojects.com" }, .{ "docker", "docs.docker.com" },
    .{ "kotlin", "kotlinlang.org" },        .{ "php", "php.net" },                     .{ "nuxt", "nuxt.com" },
};
fn ecoHost(first_word: []const u8) ?[]const u8 {
    for (eco_map) |e| {
        if (eqlCi(e[0], first_word)) return e[1];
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
fn queryHasVersion(query: []const u8) bool {
    var i: usize = 0;
    while (i + 2 < query.len) : (i += 1) {
        if (query[i] >= '0' and query[i] <= '9' and query[i + 1] == '.' and query[i + 2] >= '0' and query[i + 2] <= '9') return true;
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
fn adjustDocsScores(results: *List(Res), query: []const u8, eco: ?[]const u8) void {
    const req_version = extractVersion(query);
    for (results.items) |*r| {
        const h = hostOf(r.url);
        if (containsCi(h, "docs.") or startsWithCi(h, "docs") or indexOfCi(r.url, "/docs/", 0) != null or indexOfCi(r.url, "/documentation/", 0) != null) r.score *= 1.6;
        if (req_version) |v| {
            // Explicit version named (e.g. "python 3.11"): exact-version
            // URLs win outright; /latest/ pointers and other versions lose.
            if (urlHasVersion(r.url, v)) {
                r.score *= 3.0;
            } else {
                if (hasVersionSegment(r.url)) r.score *= 0.15;
                if (containsCi(r.url, "/latest/") or containsCi(r.url, "/stable/")) r.score *= 0.4;
            }
        } else {
            if (containsCi(r.url, "/latest/") or containsCi(r.url, "/stable/")) r.score *= 1.15;
            // Dotted-version URLs are usually stale snapshots: demote hard unless named.
            if (hasVersionSegment(r.url)) r.score *= 0.15;
        }
        // Localized duplicates (/ko/docs/..., /de/...) waste top slots.
        const pfx = blk: {
            const after = if (std.mem.indexOf(u8, r.url, "://")) |p| r.url[p + 3 ..] else r.url;
            const slash = std.mem.indexOfScalar(u8, after, '/') orelse break :blk "";
            break :blk after[slash + 1 ..];
        };
        const seg_end = std.mem.indexOfScalar(u8, pfx, '/') orelse pfx.len;
        for ([_][]const u8{ "ko", "de", "es", "fr", "ja", "ru", "it", "ar", "hi", "pt-br", "zh-cn", "zh-tw" }) |loc| {
            if (eqlCi(pfx[0..seg_end], loc)) r.score *= 0.5;
        }
        if (eco) |e| {
            // Official ecosystem host must beat multi-source blog fusion.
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
fn looksLikeUrl(s: []const u8) bool {
    const t = trim(s);
    if (t.len == 0 or std.mem.indexOfScalar(u8, t, ' ') != null or std.mem.indexOfScalar(u8, t, '\t') != null) return false;
    if (startsWithCi(t, "http://") or startsWithCi(t, "https://") or startsWithCi(t, "www.")) return true;
    const h = hostOf(t);
    const dot = std.mem.lastIndexOfScalar(u8, h, '.') orelse return false;
    if (dot == 0 or dot + 1 >= h.len) return false;
    for (h[dot + 1 ..]) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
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
    \\
    \\Explicit (optional):
    \\  qany search <query>
    \\  qany fetch <url>
    \\
;

fn byScore(_: void, a: Res, b: Res) bool {
    return a.score > b.score;
}

fn runSearch(out: *std.Io.Writer.Allocating, query: []const u8, docs_mode: bool, eco: ?[]const u8) !bool {
    var results: List(Res) = .empty;
    // Brave fuzzy-matches long queries, so it keeps the verbatim query; Wikipedia below does not.
    {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://search.brave.com/search?q={s}&source=web", .{enc});
        if ((get(u) catch null)) |f| {
            if (statusOk(f.status)) parseBrave(f.body, &results) catch {};
        }
    }
    // html endpoint only if lite yielded nothing: on a 202 page, a second request worsens rate-limiting.
    {
        const enc = try percentEncode(query, false);
        const before = results.items.len;
        var lite_200 = false;
        const u = try std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc});
        if ((get(u) catch null)) |f| {
            lite_200 = @backingInt(f.status) == 200;
            if (statusOk(f.status)) parseDDG(f.body, &results) catch {};
        }
        if (lite_200 and results.items.len == before) {
            const u_html = try std.fmt.allocPrint(g_alloc, "https://html.duckduckgo.com/html/?q={s}", .{enc});
            if ((get(u_html) catch null)) |f| {
                if (statusOk(f.status)) parseDDG(f.body, &results) catch {};
            }
        }
        // Long queries draw DDG's 202 challenge; retry once with salient terms only.
        if (results.items.len == before or query.len > 60) {
            const short_terms = shortQueryTerms(query) catch &.{};
            if (short_terms.len > 0) {
                const short_q = std.mem.join(g_alloc, " ", short_terms) catch query;
                if (!std.mem.eql(u8, short_q, query)) {
                    const enc2 = percentEncode(short_q, false) catch query;
                    const u_short = std.fmt.allocPrint(g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc2}) catch query;
                    if ((get(u_short) catch null)) |f| {
                        if (statusOk(f.status)) parseDDG(f.body, &results) catch {};
                    }
                }
            }
        }
    }
    {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://search.marginalia.nu/search?query={s}", .{enc});
        if ((get(u) catch null)) |f| {
            if (statusOk(f.status)) parseMargHtml(f.body, &results) catch {};
        }
    }
    if (g_marg_explicit) {
        const enc = try percentEncode(query, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://api2.marginalia-search.com/search?query={s}&count=10", .{enc});
        const f = fetchH(u, &.{
            .{ .name = "API-Key", .value = g_marg_key },
            .{ .name = "Accept", .value = "application/json" },
        }) catch null;
        if (f) |fr| {
            if (statusOk(fr.status)) parseMarginalia(fr.body, &results) catch {};
        }
    }
    // Wikipedia only as fallback in docs mode: it pollutes official results.
    if (!docs_mode or results.items.len == 0) {
        // Wikipedia search ANDs its terms: a 30-word question returns nothing.
        // Long queries go in as their first few salient terms.
        var wiki_q: []const u8 = query;
        if (query.len > 60) {
            const st = shortQueryTerms(query) catch &.{};
            if (st.len > 0) wiki_q = std.mem.join(g_alloc, " ", st[0..@min(st.len, 3)]) catch query;
        }
        const enc = try percentEncode(wiki_q, false);
        const u = try std.fmt.allocPrint(g_alloc, "https://en.wikipedia.org/w/api.php?action=query&generator=search&gsrsearch={s}&gsrlimit=5&prop=extracts&exintro=1&explaintext=1&format=json", .{enc});
        if ((get(u) catch null)) |f| {
            if (statusOk(f.status)) parseWiki(f.body, &results) catch {};
        }
    }
    const terms = if (query.len > 60) (shortQueryTerms(query) catch try queryTerms(query)) else try queryTerms(query);
    const need_digit = queryNeedsDigit(query);
    const current_val = maxYearIn(query) == 0 and (containsCi(query, "population") or containsCi(query, "price") or containsCi(query, "cost") or containsCi(query, "today") or containsCi(query, "current") or containsCi(query, "latest"));
    const min_hits: usize = if (terms.len < 2) 1 else @max(2, (terms.len + 1) / 2);
    const why_how = blk: {
        const fwq = firstWord(trim(query)).word;
        if (eqlCi(fwq, "why") or eqlCi(fwq, "how")) break :blk true;
        // Long questions bury the why/how.
        break :blk query.len > 60 and (containsCi(query, " why ") or containsCi(query, " how do") or containsCi(query, " how to") or containsCi(query, " how can"));
    };
    // llms.txt at the eco host is the cleanest latest-version source when it exists.
    var docs_ans: ?Sent = null;
    var docs_ans_url: []const u8 = "";
    // llms.txt at a docs root always describes the latest release; never let
    // it answer a version-pinned query with the wrong version.
    if (docs_mode and extractVersion(query) == null) {
        if (eco) |host| {
            for ([_][]const u8{ "/llms-full.txt", "/llms.txt" }) |path| {
                const u = std.fmt.allocPrint(g_alloc, "https://{s}{s}", .{ host, path }) catch continue;
                const f = get(u) catch continue;
                if (!statusOk(f.status) or f.body.len < 300) continue;
                const text = f.body[0..@min(f.body.len, 2_000_000)];
                if (bestSentences(text, terms, 2.0, min_hits, false, why_how, need_digit, 0, current_val)) |ds| {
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
    if (docs_mode) adjustDocsScores(&results, query, eco);
    std.mem.sort(Res, results.items, {}, byScore);
    // Score multipliers alone lose to multi-source fusion; partition eco results to the front.
    if (docs_mode) {
        if (eco) |e| {
            var tier0: List(Res) = .empty;
            var tier1: List(Res) = .empty;
            var tier2: List(Res) = .empty;
            var rest: List(Res) = .empty;
            const req_v = extractVersion(query);
            for (results.items) |r| {
                if (!containsCi(hostOf(r.url), e)) {
                    try rest.append(g_alloc, r);
                } else if (req_v) |v| {
                    if (urlHasVersion(r.url, v)) {
                        try tier0.append(g_alloc, r);
                    } else {
                        try tier2.append(g_alloc, r);
                    }
                } else if (extractVersion(r.url) == null) {
                    try tier0.append(g_alloc, r);
                } else {
                    // Versioned eco URLs still beat third-party sources: some ecosystems have nothing else.
                    try tier1.append(g_alloc, r);
                }
            }
            for (tier1.items, 0..) |rv, i| {
                var j = i;
                while (j > 0) : (j -= 1) {
                    const a = versionParts(tier1.items[j - 1].url);
                    const b = versionParts(rv.url);
                    const less = (a[0] < b[0]) or (a[0] == b[0] and (a[1] < b[1] or (a[1] == b[1] and a[2] < b[2])));
                    if (!less) break;
                    tier1.items[j] = tier1.items[j - 1];
                }
                tier1.items[j] = rv;
            }
            var front: List(Res) = .empty;
            try front.appendSlice(g_alloc, tier0.items);
            try front.appendSlice(g_alloc, tier1.items);
            try front.appendSlice(g_alloc, tier2.items);
            if (front.items.len > 0) {
                try front.appendSlice(g_alloc, rest.items);
                results.items = front.items;
            }
        }
    }

    var recent_year: u32 = 0;
    for (results.items[0..@min(results.items.len, 8)]) |r| {
        recent_year = @max(recent_year, maxYearIn(r.title));
        recent_year = @max(recent_year, maxYearIn(r.url));
        recent_year = @max(recent_year, maxYearIn(r.snippet));
    }
    var doc_texts: List([]const u8) = .empty;
    var doc_res_idx: List(usize) = .empty;
    var doc_is_snip: List(bool) = .empty;
    var seen_hosts: List([]const u8) = .empty;
    var fetched: usize = 0;
    // Pool: fetched text for the first 3 eligible results, plus top-8 snippets (blocked pages still answer via excerpt); snippets lose 0.6 so fetched pages win ties.
    // shortcut: snippet sentences are engine excerpts, treated as verbatim from that source.
    const pool = @min(results.items.len, 8);
    for (results.items[0..pool], 0..) |r, idx| {
        const h = hostOf(r.url);
        var same_host: usize = 0;
        for (seen_hosts.items) |sh| {
            if (eqlCi(sh, h)) same_host += 1;
        }
        var page_text: ?[]const u8 = null;
        if (fetched < 3 and same_host < 2) {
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
    // Only gate-passing candidates compete for best/second; a failing high scorer must not suppress a passing answer.
    var best: ?Sent = null;
    var second: ?Sent = null;
    for (doc_texts.items, 0..) |text, di| {
        const ridx = doc_res_idx.items[di];
        if (docs_mode) {
            if (eco) |e| {
                if (!containsCi(hostOf(results.items[ridx].url), e)) continue;
            }
        }
        const rank_bonus: f32 = if (ridx < 5) @as(f32, @floatFromInt(5 - ridx)) * 0.4 else 0;
        const bonus = rank_bonus - (if (doc_is_snip.items[di]) @as(f32, 0.6) else 0);
        if (bestSentences(text, terms, bonus, min_hits, doc_is_snip.items[di], why_how, need_digit, recent_year, current_val)) |s0| {
            var s = s0;
            s.doc = di;
            const hits_ok = s.hits >= min_hits or (terms.len == 2 and s.hits == 1 and s.pat);
            if (s.score <= 5.0 or !hits_ok) continue;
            if (best == null or s.score > best.?.score) {
                if (best) |old| {
                    if (doc_res_idx.items[old.doc] != ridx) second = old;
                }
                best = s;
            } else if (second == null or (ridx != doc_res_idx.items[best.?.doc] and s.score > second.?.score)) {
                second = s;
            }
        }
    }

    if (docs_ans) |d| {
        try out.writer.print("Docs, latest version, verbatim from {s}:\n{s}\n\n", .{ docs_ans_url, try collapseWs(d.text) });
    } else if (best) |b| {
        const docs_ok = !docs_mode or eco == null or containsCi(hostOf(results.items[doc_res_idx.items[b.doc]].url), eco.?);
        const hits_ok = b.hits >= min_hits or (terms.len == 2 and b.hits == 1 and b.pat);
        if (b.score > 5.0 and hits_ok and docs_ok) {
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
            // Token overlap is weak evidence, not claim agreement (every page
            // about a topic shares its vocabulary), so say what was checked.
            if (support > 0) {
                try out.writer.print("Answer, verbatim (matching terms in {d} other source{s}):\n", .{ support, if (support == 1) "" else "s" });
            } else {
                try out.writer.print("Answer, verbatim from the top source:\n", .{});
            }
            try out.writer.print("{s} [{d}]\n", .{ try collapseWs(b.text), doc_res_idx.items[b.doc] + 1 });
            if (second) |s2| {
                if (s2.score > 5.0 and s2.hits >= min_hits and doc_res_idx.items[s2.doc] != doc_res_idx.items[b.doc] and sharedLongTokens(b.text, s2.text) >= 2) {
                    try out.writer.print("{s} [{d}]\n", .{ try collapseWs(s2.text), doc_res_idx.items[s2.doc] + 1 });
                }
            }
            try out.writer.print("\n", .{});
        }
    }
    const show = @min(results.items.len, 8);
    for (results.items[0..show], 0..) |r, i| {
        try out.writer.print("{d}. {s}: {s}\n", .{ i + 1, r.title, hostOf(r.url) });
        if (r.snippet.len > 0) try out.writer.print("   {s}\n", .{r.snippet});
        try out.writer.print("   {s}\n", .{r.url});
    }
    return true;
}

fn runFetch(out: *std.Io.Writer.Allocating, url_raw: []const u8) !bool {
    const url = withScheme(trim(url_raw));
    if (githubFetch(url)) |text| {
        const shown = truncateWords(text, 20000);
        try out.writer.print("{s}\n", .{shown});
        if (shown.len < text.len) try out.writer.print("\n… [truncated]\n", .{});
        return true;
    }
    const p = fetchPage(url) orelse return false;
    if (p.title.len > 0) try out.writer.print("{s}\n{s}\n\n", .{ url, p.title }) else try out.writer.print("{s}\n\n", .{url});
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

fn run(init: std.process.Init) !u8 {
    g_alloc = init.arena.allocator();
    const io = init.io;
    g_client = .{ .allocator = g_alloc, .io = io };
    // environ_map, not minimal.environ.getPosix: the latter hits a std bug
    // on Windows (Environ.GlobalBlock.view missing) and won't compile there.
    if (init.environ_map.get("MARGINALIA_API_KEY")) |k| {
        if (k.len > 0) {
            g_marg_key = k;
            g_marg_explicit = true;
        }
    }

    var out = std.Io.Writer.Allocating.init(g_alloc);
    const all_args = try init.minimal.args.toSlice(g_alloc);
    const args = if (all_args.len > 0) all_args[1..] else all_args;
    var code: u8 = 0;
    if (args.len == 0) {
        try out.writer.print("{s}", .{usage});
    } else {
        const input = try std.mem.join(g_alloc, " ", args);
        const trimmed = trim(input);
        const fw = firstWord(trimmed);
        var handled = true;
        // help/fetch/get/open only when they really mean it: a bare "help me ..."
        // or "fetch rewards login" is a search query, not a subcommand.
        if (eqlCi(trimmed, "help") or eqlCi(trimmed, "-h") or eqlCi(trimmed, "--help")) {
            try out.writer.print("{s}", .{usage});
        } else if ((eqlCi(fw.word, "fetch") or eqlCi(fw.word, "get") or eqlCi(fw.word, "open")) and (fw.rest.len == 0 or looksLikeUrl(firstWord(fw.rest).word))) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: fetch needs a URL\n{s}", .{usage});
                code = 2;
            } else if (!try runFetch(&out, firstWord(fw.rest).word)) {
                try out.writer.print("qany: could not fetch {s}\n", .{fw.rest});
                code = 1;
            }
        } else if (eqlCi(fw.word, "search")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: search needs a query\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, false, null)) {
                try out.writer.print("qany: no results. All search sources unreachable or blocked\n", .{});
                code = 1;
            }
        } else if (eqlCi(fw.word, "docs") or eqlCi(fw.word, "doc") or eqlCi(fw.word, "documentation")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: docs needs a topic, e.g. qany docs zig http client\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, true, ecoHost(firstWord(fw.rest).word))) {
                try out.writer.print("qany: no docs results. All search sources unreachable or blocked\n", .{});
                code = 1;
            }
        } else if (looksLikeUrl(trimmed)) {
            if (!try runFetch(&out, trimmed)) {
                try out.writer.print("qany: could not fetch {s}\n", .{trimmed});
                code = 1;
            }
        } else if (secondWord(trimmed)) |sw| blk: {
            if (eqlCi(sw.b, "docs") or eqlCi(sw.b, "documentation")) {
                const q = try std.fmt.allocPrint(g_alloc, "{s} {s}", .{ sw.a, sw.rest });
                if (!try runSearch(&out, q, true, ecoHost(sw.a))) {
                    try out.writer.print("qany: no docs results. All search sources unreachable or blocked\n", .{});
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
            if (!try runSearch(&out, trimmed, false, null)) {
                try out.writer.print("qany: no results. All search sources unreachable or blocked\n", .{});
                code = 1;
            }
        }
    }

    var stdout_buf: [8192]u8 = undefined;
    var sw = std.Io.File.Writer.init(.stdout(), io, &stdout_buf);
    try sw.interface.writeAll(out.written());
    try sw.interface.flush();
    return code;
}

pub fn main(init: std.process.Init) void {
    const code = run(init) catch |e| {
        std.debug.print("qany: {s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    if (code != 0) std.process.exit(code);
}
