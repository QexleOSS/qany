const std = @import("std");
const List = std.ArrayList;
const util = @import("util.zig");

pub const skip_tags = [_][]const u8{ "script", "style", "head", "nav", "header", "footer", "noscript", "svg", "form", "button", "iframe", "select", "dialog", "aside", "figcaption" };
pub const block_tags = [_][]const u8{ "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "main", "table", "ul", "ol", "blockquote", "pre", "figure", "figcaption", "br", "hr", "dt", "dd" };

pub fn namedEntity(ent: []const u8) ?[]const u8 {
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
pub fn htmlToText(html: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var i: usize = 0;
    var skipping = false;
    var skip_buf: [16]u8 = undefined;
    var skip_len: usize = 0;
    var skip_depth: usize = 0;
    var in_pre = false;
    while (i < html.len) {
        const c = html[i];
        if (c == 0xC2 and i + 1 < html.len and html[i + 1] == 0xB6) {
            i += 2;
            continue;
        }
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
            while (j < html.len and util.isAlnum(html[j])) j += 1;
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
            if (util.eqlCi(name, "pre")) in_pre = !closing;
            if (skipping) {
                if (util.eqlCi(name, skip_buf[0..skip_len])) {
                    if (closing) {
                        skip_depth -= 1;
                        if (skip_depth == 0) skipping = false;
                    } else if (!self_closing) {
                        skip_depth += 1;
                    }
                }
            } else if (!closing and !self_closing and (util.inList(&skip_tags, name) or util.containsAnyCi(html[i .. i + gt + 1], &.{ "p-lang", "interlanguage", "language-selector", "vector-toc", "id=\"toc\"", "infobox", "hatnote", "thumbcaption", "navbox", "sphinxsidebar", "sidebar ", "sidebar\"" }))) {
                skipping = true;
                skip_depth = 1;
                skip_len = @min(name.len, skip_buf.len);
                for (name[0..skip_len], 0..) |ch, k| skip_buf[k] = util.lower(ch);
            } else if (util.inList(&block_tags, name)) {
                if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(util.g_alloc, '\n');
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
                if (util.eqlCi(ent, "amp")) try out.append(util.g_alloc, '&') else if (util.eqlCi(ent, "lt")) try out.append(util.g_alloc, '<') else if (util.eqlCi(ent, "gt")) try out.append(util.g_alloc, '>') else if (util.eqlCi(ent, "quot")) try out.append(util.g_alloc, '"') else if (util.eqlCi(ent, "apos") or std.mem.eql(u8, ent, "#39")) try out.append(util.g_alloc, '\'') else if (util.eqlCi(ent, "nbsp")) try out.append(util.g_alloc, ' ') else if (namedEntity(ent)) |u| try out.appendSlice(util.g_alloc, u) else if (ent.len > 1 and ent[0] == '#') {
                    if (ent.len > 2 and (ent[1] == 'x' or ent[1] == 'X')) {
                        var cp: u32 = 0;
                        var bad = false;
                        for (ent[2..]) |h| {
                            if (util.hexVal(h)) |v| cp = cp * 16 + v else bad = true;
                        }
                        if (!bad) try util.appendCp(&out, cp) else handled = false;
                    } else {
                        const cp = std.fmt.parseInt(u32, ent[1..], 10) catch 0;
                        if (cp != 0) try util.appendCp(&out, cp) else handled = false;
                    }
                } else handled = false;
                if (handled) {
                    i += s + 1;
                    continue;
                }
            }
            try out.append(util.g_alloc, '&');
            i += 1;
            continue;
        }
        if (c == ' ' or c == '\t' or c == '\r') {
            if (in_pre) {
                try out.append(util.g_alloc, c);
                i += 1;
                continue;
            }
            if (out.items.len > 0 and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '\n') try out.append(util.g_alloc, ' ');
            i += 1;
            continue;
        }
        if (c == '\n') {
            if (in_pre) {
                if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(util.g_alloc, '\n');
            } else if (out.items.len > 0 and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '\n') {
                try out.append(util.g_alloc, ' ');
            }
            i += 1;
            continue;
        }
        try out.append(util.g_alloc, c);
        i += 1;
    }
    return out.items;
}
pub fn stripInline(html: []const u8) ![]const u8 {
    return (try util.collapseWs(try htmlToText(html)));
}
pub fn titleOf(html: []const u8) ![]const u8 {
    const t = util.indexOfCi(html, "<title", 0) orelse return "";
    const gt = std.mem.indexOfScalar(u8, html[t..], '>') orelse return "";
    const start = t + gt + 1;
    const end = util.indexOfCi(html, "</title>", start) orelse return "";
    return try stripInline(html[start..end]);
}
pub fn countOccurrences(hay: []const u8, needle: []const u8) usize {
    var n: usize = 0;
    var pos: usize = 0;
    while (util.indexOfCi(hay, needle, pos)) |m| {
        n += 1;
        pos = m + needle.len;
    }
    return n;
}
pub fn bodyToText(body: []const u8) ![]const u8 {
    var region = body;
    var is_wiki = false;
    if (util.indexOfCi(body, "id=\"mw-content-text\"", 0)) |m| {
        is_wiki = true;
        const start = (std.mem.indexOfScalar(u8, body[m..], '>') orelse 0) + m + 1;
        const end = util.indexOfCi(body, "printfooter", m) orelse @min(body.len, m + 800_000);
        region = body[start..end];
    } else if (util.indexOfCi(body, "role=\"main\"", 0)) |m| {
        const start = (std.mem.indexOfScalar(u8, body[m..], '>') orelse 0) + m + 1;
        const end = util.indexOfCi(body, "sphinxsidebar", m) orelse util.indexOfCi(body, "</body>", m) orelse @min(body.len, m + 500_000);
        region = body[start..end];
    } else if (util.indexOfCi(body, "<main", 0)) |m| {
        const end = util.indexOfCi(body, "</main>", m) orelse @min(body.len, m + 500_000);
        region = body[m..end];
    } else if (countOccurrences(body, "</article>") <= 2) {
        if (util.indexOfCi(body, "<article", 0)) |m| {
            const end = util.indexOfCi(body, "</article>", m) orelse @min(body.len, m + 500_000);
            region = body[m..end];
        }
    }
    const text = try htmlToText(region);
    return if (is_wiki) try stripCitations(text) else text;
}
pub fn stripCitations(text: []const u8) ![]const u8 {
    var out: List(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '[') {
            var j = i + 1;
            var any_digit = false;
            while (j < text.len and ((text[j] >= '0' and text[j] <= '9') or text[j] == ',' or text[j] == ' ' or text[j] == '.')) {
                if (text[j] >= '0' and text[j] <= '9') any_digit = true;
                j += 1;
            }
            if (any_digit and j < text.len and text[j] == ']') {
                i = j + 1;
                continue;
            }
        }
        try out.append(util.g_alloc, text[i]);
        i += 1;
    }
    return out.items;
}
