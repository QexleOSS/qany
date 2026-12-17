const std = @import("std");
const List = std.ArrayList;
const util = @import("util.zig");

pub const loc_codes = [_][]const u8{ "ko", "de", "es", "fr", "ja", "ru", "it", "ar", "hi", "pt", "pt-br", "zh-cn", "zh-tw", "zh-hans", "zh-hant" };
pub fn isLocalizedFirstLabel(host: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, host, '.') orelse return false;
    return util.inList(&loc_codes, host[0..dot]);
}
pub fn isCommunityHost(host: []const u8) bool {
    return util.startsWithAnyCi(host, &.{ "users.", "forum.", "community.", "discuss.", "blog." });
}
pub fn hostIsEco(host: []const u8, eco: []const u8) bool {
    if (util.eqlCi(host, eco)) return true;
    if (host.len <= eco.len + 1) return false;
    return host[host.len - eco.len - 1] == '.' and util.eqlCi(host[host.len - eco.len ..], eco);
}
pub fn queryIsAscii(query: []const u8) bool {
    for (query) |c| {
        if (c >= 0x80) return false;
    }
    return true;
}
pub fn urlLocalePrefix(url: []const u8) ?[]const u8 {
    const after = util.urlNoScheme(url);
    const slash = std.mem.indexOfScalar(u8, after, '/') orelse return null;
    const pfx = after[slash + 1 ..];
    const seg_end = std.mem.indexOfScalar(u8, pfx, '/') orelse pfx.len;
    const seg = pfx[0..seg_end];
    return if (util.inList(&loc_codes, seg)) seg else null;
}
pub fn isForeignLocalizedUrl(url: []const u8, query: []const u8) bool {
    if (!queryIsAscii(query)) return false;
    const loc = urlLocalePrefix(url) orelse return false;
    var qi: usize = 0;
    while (util.nextTok(query, &qi)) |tk| {
        if (util.eqlCi(tk.tok, loc)) return false;
    }
    return true;
}
pub fn ecoHostOk(host: []const u8, eco: []const u8) bool {
    return hostIsEco(host, eco) and !isLocalizedSubdomain(host, eco) and !isCommunityHost(host);
}
pub fn ecoUrlOk(url: []const u8, eco: []const u8, query: []const u8) bool {
    return ecoHostOk(util.hostOf(url), eco) and !isForeignLocalizedUrl(url, query);
}
pub fn isDocsishUrl(url: []const u8) bool {
    const h = util.hostOf(url);
    var it = std.mem.splitScalar(u8, h, '.');
    while (it.next()) |lab| {
        if (util.eqlCi(lab, "docs")) return true;
    }
    return util.indexOfCi(url, "/docs/", 0) != null or util.indexOfCi(url, "/documentation/", 0) != null;
}
pub fn hostHasEcoNameExact(host: []const u8, name: []const u8) bool {
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |lab| {
        if (lab.len < name.len or !util.eqlCi(lab[0..name.len], name)) continue;
        var rem = lab[name.len..];
        while (rem.len > 0 and (rem[0] == '-' or rem[0] == '_')) rem = rem[1..];
        if (rem.len == 0 or util.eqlCi(rem, "lang") or util.eqlCi(rem, "js")) return true;
    }
    return false;
}
pub fn hostHasEcoName(host: []const u8, name: []const u8) bool {
    if (hostHasEcoNameExact(host, name)) return true;
    if (name.len < 5) return false;
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |lab| {
        if (lab.len > name.len and util.eqlCi(lab[0..name.len], name)) return true;
    }
    return false;
}
pub fn inferEcoHost(results: *List(util.Res), name: []const u8) ?[]const u8 {
    if (name.len < 2) return null;
    var best_host: ?[]const u8 = null;
    var best_score: f32 = 0;
    for (results.items) |r| {
        var h = util.hostOf(r.url);
        const first_lab = h[0..(std.mem.indexOfScalar(u8, h, '.') orelse h.len)];
        var title_has = false;
        {
            var ti: usize = 0;
            while (util.nextTok(r.title, &ti)) |tk| {
                if (util.eqlCi(tk.tok, name) or (name.len >= 5 and tk.tok.len > name.len and util.eqlCi(tk.tok[0..name.len], name))) title_has = true;
            }
        }
        if (!(hostHasEcoName(h, name) or title_has) or isLocalizedFirstLabel(h) or isCommunityHost(h) or util.eqlCi(first_lab, "legacy")) continue;
        if (util.startsWithCi(h, "www.")) h = h[4..];
        var total: f32 = 0;
        for (results.items) |r2| {
            var h2 = util.hostOf(r2.url);
            if (util.startsWithCi(h2, "www.")) h2 = h2[4..];
            if (!util.eqlCi(h2, h)) continue;
            const docsish = isDocsishUrl(r2.url);
            total += if (docsish) r2.score * 3.0 else r2.score;
        }
        if (hostHasEcoNameExact(h, name)) total *= 1.5;
        const last_dot = std.mem.lastIndexOfScalar(u8, h, '.') orelse h.len;
        if (std.mem.count(u8, h, ".") >= 2 and h.len - last_dot - 1 == 2) total *= 0.25;
        if (total > best_score) {
            best_score = total;
            best_host = h;
        }
    }
    return best_host;
}
pub fn knownEcoHost(name0: []const u8) ?[]const u8 {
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
        if (util.eqlCi(name, e[0])) return e[1];
    }
    return null;
}
pub fn hasVersionSegment(url: []const u8) bool {
    var it = std.mem.splitScalar(u8, url, '/');
    while (it.next()) |seg| {
        const s = util.trim(seg);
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
pub fn urlHasVersion(url: []const u8, v: []const u8) bool {
    const needles = [_][]const u8{ "/{s}/", "/v{s}/", "@{s}", "-{s}/", "-{s}-", "/{s}?", "/{s}#", "/{s}.", "-{s}." };
    for (needles) |tpl| {
        const cut = std.mem.indexOf(u8, tpl, "{s}") orelse continue;
        const n = std.fmt.allocPrint(util.g_alloc, "{s}{s}{s}", .{ tpl[0..cut], v, tpl[cut + 3 ..] }) catch continue;
        if (util.containsCi(url, n)) return true;
    }
    if (std.mem.endsWith(u8, url, v)) {
        const p = url.len - v.len;
        if (p == 0 or url[p - 1] == '/' or url[p - 1] == 'v' or url[p - 1] == '-' or url[p - 1] == '@') return true;
    }
    return false;
}
pub fn isLocalizedSubdomain(host: []const u8, eco: []const u8) bool {
    if (host.len <= eco.len + 1 or !std.mem.endsWith(u8, host, eco) or host[host.len - eco.len - 1] != '.') return false;
    return util.inList(&loc_codes, host[0 .. host.len - eco.len - 1]);
}
pub fn urlVersionSegment(url: []const u8) ?[]const u8 {
    const after = util.urlNoScheme(url);
    const slash = std.mem.indexOfScalar(u8, after, '/') orelse return null;
    var it = std.mem.splitScalar(u8, after[slash + 1 ..], '/');
    while (it.next()) |seg| {
        var s = util.trim(seg);
        if (s.len > 1 and (s[0] == 'v' or s[0] == 'V')) s = s[1..];
        if (s.len == 0 or s.len > 12) continue;
        var ok = true;
        var any_digit = false;
        for (s) |ch| {
            if (ch >= '0' and ch <= '9') any_digit = true else if (ch != '.') {
                ok = false;
                break;
            }
        }
        if (ok and any_digit and s[s.len - 1] != '.') return seg;
    }
    return null;
}
pub fn adjustDocsScores(results: *List(util.Res), query: []const u8, eco: ?[]const u8) void {
    const req_version = util.extractVersion(query);
    for (results.items) |*r| {
        const h = util.hostOf(r.url);
        if (util.startsWithCi(h, "legacy.")) r.score *= 0.25;
        if (util.containsCi(h, "docs.") or util.startsWithCi(h, "docs") or util.indexOfCi(r.url, "/docs/", 0) != null or util.indexOfCi(r.url, "/documentation/", 0) != null) r.score *= 1.6;
        if (req_version) |v| {
            if (urlHasVersion(r.url, v)) {
                r.score *= 3.0;
            } else {
                if (hasVersionSegment(r.url)) r.score *= 0.15;
                if (util.containsCi(r.url, "/latest/") or util.containsCi(r.url, "/stable/")) r.score *= 0.4;
            }
        } else {
            if (util.containsCi(r.url, "/latest/") or util.containsCi(r.url, "/stable/")) r.score *= 1.15;
            if (hasVersionSegment(r.url)) r.score *= 0.15;
        }
        if (isForeignLocalizedUrl(r.url, query)) r.score *= 0.05;
        if (eco) |e| {
            if (isLocalizedSubdomain(h, e)) r.score *= 0.05;
            if (hostIsEco(h, e)) {
                var topical = false;
                var qi: usize = 0;
                while (util.nextTok(query, &qi)) |tk| {
                    if (tk.tok.len < 4 or util.containsCi(e, tk.tok)) continue;
                    if (util.containsCi(r.title, tk.tok) or util.containsCi(r.url, tk.tok)) topical = true;
                }
                if (isDocsishUrl(r.url) or topical) r.score *= 4.0;
            }
        }
    }
}
