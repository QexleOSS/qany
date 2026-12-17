const std = @import("std");
const List = std.ArrayList;
const fetch = @import("fetch.zig");
const html = @import("html.zig");
const util = @import("util.zig");

pub fn githubReadme(owner: []const u8, repo: []const u8) ?[]const u8 {
    const api = std.fmt.allocPrint(util.g_alloc, "https://api.github.com/repos/{s}/{s}", .{ owner, repo }) catch return null;
    const raw_main = std.fmt.allocPrint(util.g_alloc, "https://raw.githubusercontent.com/{s}/{s}/main/README.md", .{ owner, repo }) catch return null;
    const raw_master = std.fmt.allocPrint(util.g_alloc, "https://raw.githubusercontent.com/{s}/{s}/master/README.md", .{ owner, repo }) catch return null;
    const gh_hdr = [_]std.http.Header{.{ .name = "Accept", .value = util.GH_JSON }};
    const acc_hdr = [_]std.http.Header{.{ .name = "Accept", .value = util.ACCEPT }};
    const init_slots = util.g_alloc.alloc(fetch.ParallelSlot, 3) catch return null;
    init_slots[0] = .{ .url = api, .extra = &gh_hdr };
    init_slots[1] = .{ .url = raw_main, .extra = &acc_hdr };
    init_slots[2] = .{ .url = raw_master, .extra = &acc_hdr };
    fetch.fetchMany(init_slots);
    fetch.waitOne(&init_slots[0]);
    var branch: []const u8 = "main";
    if (init_slots[0].status) |st| {
        if (fetch.statusOk(st)) {
            util.g_any_ok.store(true, .release);
            if (util.jsonField(init_slots[0].body, "default_branch")) |b| branch = b;
        }
    }
    var tried_readme_md = false;
    if (std.mem.eql(u8, branch, "main")) {
        tried_readme_md = true;
        fetch.waitOne(&init_slots[1]);
        if (init_slots[1].status) |st| {
            if (fetch.statusOk(st) and init_slots[1].body.len > 10) {
                util.g_any_ok.store(true, .release);
                return init_slots[1].body;
            }
        }
    } else if (std.mem.eql(u8, branch, "master")) {
        tried_readme_md = true;
        fetch.waitOne(&init_slots[2]);
        if (init_slots[2].status) |st| {
            if (fetch.statusOk(st) and init_slots[2].body.len > 10) {
                util.g_any_ok.store(true, .release);
                return init_slots[2].body;
            }
        }
    }
    const all_names = [_][]const u8{ "README.md", "readme.md", "README.rst", "README.txt", "README" };
    const names = if (tried_readme_md) all_names[1..] else all_names[0..];
    const slots = util.g_alloc.alloc(fetch.ParallelSlot, names.len) catch return null;
    var n: usize = 0;
    for (names) |name| {
        const raw = std.fmt.allocPrint(util.g_alloc, "https://raw.githubusercontent.com/{s}/{s}/{s}/{s}", .{ owner, repo, branch, name }) catch continue;
        slots[n] = .{ .url = raw, .extra = &acc_hdr };
        n += 1;
    }
    fetch.fetchMany(slots[0..n]);
    for (slots[0..n]) |*s| {
        fetch.waitOne(s);
        if (s.status) |st| {
            if (fetch.statusOk(st) and s.body.len > 10) {
                util.g_any_ok.store(true, .release);
                return s.body;
            }
        }
    }
    return null;
}
pub fn githubFetch(url: []const u8) ?[]const u8 {
    if (!util.containsCi(util.hostOf(url), "github.com")) return null;
    const segs = util.splitPath(url);
    if (segs.len < 2) return null;
    const owner = segs[0];
    var repo = segs[1];
    if (std.mem.endsWith(u8, repo, ".git")) repo = repo[0 .. repo.len - 4];
    if (segs.len >= 4 and util.eqlCi(segs[2], "blob")) {
        const raw = std.fmt.allocPrint(util.g_alloc, "https://raw.githubusercontent.com/{s}/{s}/{s}", .{ owner, repo, joinFrom(segs, 3) }) catch return null;
        return fetch.getBody(raw);
    }
    if (segs.len == 2) {
        if (githubReadme(owner, repo)) |readme| {
            const head = std.fmt.allocPrint(util.g_alloc, "# {s}/{s}\n\n", .{ owner, repo }) catch return readme;
            return std.mem.concat(util.g_alloc, u8, &.{ head, readme }) catch readme;
        }
    }
    return null;
}
pub fn segAfter(url: []const u8, marker: []const u8) ?[]const u8 {
    const segs = util.splitPath(url);
    if (segs.len < 2) return null;
    for (segs[0 .. segs.len - 1], 0..) |s, i| {
        if (!util.eqlCi(s, marker)) continue;
        var id = segs[i + 1];
        if (std.mem.indexOfAny(u8, id, "?#")) |cut| id = id[0..cut];
        return if (id.len > 0) id else null;
    }
    return null;
}
fn getBodyRetry(url: []const u8, tries: usize) ?[]const u8 {
    var n: usize = 0;
    while (n < tries) : (n += 1) {
        if (fetch.getBody(url)) |b| return b;
        if (n + 1 < tries) std.Io.sleep(util.g_client.io, .{ .nanoseconds = 500_000_000 }, .awake) catch {};
    }
    return null;
}
pub fn redditFetch(url: []const u8) ?[]const u8 {
    const h = util.hostOf(url);
    if (!util.containsCi(h, "reddit.com") and !util.eqlCi(h, "redd.it")) return null;
    const id = (segAfter(url, "comments") orelse blk: {
        const segs = util.splitPath(url);
        break :blk if (util.eqlCi(h, "redd.it") and segs.len > 0) segs[0] else null;
    }) orelse return null;
    const api = std.fmt.allocPrint(util.g_alloc, "https://arctic-shift.photon-reddit.com/api/posts/ids?ids={s}&fields=id,title,selftext,author,subreddit,num_comments", .{id}) catch return null;
    const tree_url = std.fmt.allocPrint(util.g_alloc, "https://arctic-shift.photon-reddit.com/api/comments/tree?link_id=t3_{s}&limit=500", .{id}) catch return null;
    const acc_hdr = [_]std.http.Header{.{ .name = "Accept", .value = util.ACCEPT }};
    const rslots = util.g_alloc.alloc(fetch.ParallelSlot, 2) catch return null;
    rslots[0] = .{ .url = api, .extra = &acc_hdr };
    rslots[1] = .{ .url = tree_url, .extra = &acc_hdr };
    fetch.fetchMany(rslots);
    fetch.waitOne(&rslots[0]);
    const pf_body = blk: {
        if (rslots[0].status) |st| {
            if (fetch.statusOk(st)) {
                util.g_any_ok.store(true, .release);
                break :blk rslots[0].body;
            }
        }
        std.Io.sleep(util.g_client.io, .{ .nanoseconds = 500_000_000 }, .awake) catch {};
        break :blk getBodyRetry(api, 2) orelse return null;
    };
    const title = util.jsonField(pf_body, "title") orelse return null;
    var out: List(u8) = .empty;
    out.appendSlice(util.g_alloc, "# ") catch return null;
    out.appendSlice(util.g_alloc, title) catch return null;
    const author = util.jsonField(pf_body, "author") orelse "";
    const sub = util.jsonField(pf_body, "subreddit") orelse "";
    if (author.len > 0 or sub.len > 0) {
        const meta = std.fmt.allocPrint(util.g_alloc, "\n\nby u/{s} in r/{s}\n", .{ author, sub }) catch "";
        out.appendSlice(util.g_alloc, meta) catch return null;
    }
    if (util.jsonField(pf_body, "selftext")) |self| {
        if (util.trim(self).len > 0) {
            out.appendSlice(util.g_alloc, "\n") catch return null;
            out.appendSlice(util.g_alloc, self) catch return null;
            out.append(util.g_alloc, '\n') catch return null;
        }
    }
    var cf_opt: ?fetch.Fetched = null;
    fetch.waitOne(&rslots[1]);
    if (rslots[1].status) |st| {
        if (fetch.statusOk(st)) {
            util.g_any_ok.store(true, .release);
            cf_opt = .{ .status = st, .body = rslots[1].body };
        }
    }
    if (cf_opt == null) {
        std.Io.sleep(util.g_client.io, .{ .nanoseconds = 500_000_000 }, .awake) catch {};
        if ((fetch.get(tree_url) catch null)) |cf| {
            if (fetch.statusOk(cf.status)) cf_opt = cf;
        }
    }
    if (cf_opt) |cf| {
        {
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
                        const r = util.jsonStringAt(cf.body, pos + ar + 10) catch break;
                        cauthor = r.val;
                        pos = r.end;
                        continue;
                    }
                }
                const r = util.jsonStringAt(cf.body, bpos + 8) catch break;
                const body_txt = util.trim(r.val);
                if (body_txt.len > 0 and !util.eqlCi(body_txt, "[deleted]") and !util.eqlCi(body_txt, "[removed]")) {
                    const line = std.fmt.allocPrint(util.g_alloc, "- {s}: {s}\n\n", .{ cauthor, r.val }) catch break;
                    comments.appendSlice(util.g_alloc, line) catch break;
                    n += 1;
                }
                pos = r.end;
            }
            if (comments.items.len > 0) {
                out.appendSlice(util.g_alloc, "\n## Comments\n\n") catch return out.items;
                out.appendSlice(util.g_alloc, comments.items) catch return out.items;
            }
        }
    }
    return if (out.items.len > 0) out.items else null;
}
pub fn xFetch(url: []const u8) ?[]const u8 {
    const h = util.hostOf(url);
    if (!util.containsCi(h, "x.com") and !util.containsCi(h, "twitter.com")) return null;
    const id = segAfter(url, "status") orelse return null;
    if (id.len < 5) return null;
    for (id) |c| {
        if (c < '0' or c > '9') return null;
    }
    const api = std.fmt.allocPrint(util.g_alloc, "https://cdn.syndication.twimg.com/tweet-result?id={s}&token=x", .{id}) catch return null;
    const body = fetch.getBody(api) orelse return null;
    const text = util.jsonField(body, "text") orelse return null;
    var out: List(u8) = .empty;
    if (std.mem.indexOf(u8, body, "\"user\":{")) |ui| {
        const screen = util.jsonField(body[ui..], "screen_name") orelse "";
        const name = util.jsonField(body[ui..], "name") orelse "";
        if (screen.len > 0) {
            const head = std.fmt.allocPrint(util.g_alloc, "@{s} ({s})\n\n", .{ screen, name }) catch "";
            out.appendSlice(util.g_alloc, head) catch return null;
        }
    }
    out.appendSlice(util.g_alloc, text) catch return null;
    const trimmed = util.trim(text);
    if (std.mem.indexOf(u8, body, "\"note_tweet\"") != null and trimmed.len > 0 and util.isAlnum(trimmed[trimmed.len - 1])) {
        out.appendSlice(util.g_alloc, "\n… [truncated]\n") catch return null;
    } else {
        out.append(util.g_alloc, '\n') catch return null;
    }
    return if (util.trim(out.items).len > 0) out.items else null;
}
pub fn joinFrom(segs: []const []const u8, from: usize) []const u8 {
    var out: List(u8) = .empty;
    for (segs[from..], 0..) |s, i| {
        if (i > 0) out.append(util.g_alloc, '/') catch return "";
        out.appendSlice(util.g_alloc, s) catch return "";
    }
    return out.items;
}

pub fn firstWord(s: []const u8) struct { word: []const u8, rest: []const u8 } {
    const t = util.trim(s);
    var i: usize = 0;
    while (i < t.len and t[i] != ' ' and t[i] != '\t') i += 1;
    return .{ .word = t[0..i], .rest = util.trim(t[i..]) };
}
pub fn secondWord(s: []const u8) ?struct { a: []const u8, b: []const u8, rest: []const u8 } {
    const fw = firstWord(s);
    if (fw.rest.len == 0) return null;
    const sw = firstWord(fw.rest);
    return .{ .a = fw.word, .b = sw.word, .rest = sw.rest };
}
pub fn urlishToken(s0: []const u8) []const u8 {
    var s = util.trim(s0);
    while (s.len > 0 and (s[0] == '"' or s[0] == '\'' or s[0] == '(' or s[0] == '<' or s[0] == '[')) s = s[1..];
    while (s.len > 0) {
        const c = s[s.len - 1];
        var strip = c == '"' or c == '\'' or c == '>' or c == '.' or c == ',' or c == ';';
        if (c == ')' or c == ']') {
            const open_ch: u8 = if (c == ')') '(' else '[';
            var open: usize = 0;
            var close: usize = 0;
            for (s) |ch| {
                if (ch == open_ch) open += 1 else if (ch == c) close += 1;
            }
            strip = close > open;
        }
        if (strip) s = s[0 .. s.len - 1] else break;
    }
    return s;
}
pub fn fetchVerbUrl(s: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, s, " \t");
    var verb = false;
    while (it.next()) |tok| {
        const w = urlishToken(tok);
        if (!verb and (util.eqlCi(w, "fetch") or util.eqlCi(w, "get") or util.eqlCi(w, "open"))) {
            verb = true;
            continue;
        }
        if (verb and looksLikeUrl(w) and (util.startsWithCi(w, "http://") or util.startsWithCi(w, "https://") or util.startsWithCi(w, "www."))) return w;
    }
    return null;
}
pub fn looksLikeUrl(s0: []const u8) bool {
    const t = urlishToken(s0);
    if (t.len == 0 or std.mem.indexOfScalar(u8, t, ' ') != null or std.mem.indexOfScalar(u8, t, '\t') != null) return false;
    if (util.startsWithCi(t, "http://") or util.startsWithCi(t, "https://") or util.startsWithCi(t, "www.")) return true;
    const h = util.hostOf(t);
    const dot = std.mem.lastIndexOfScalar(u8, h, '.') orelse return false;
    if (dot == 0 or dot + 1 >= h.len) return false;
    var ext = h[dot + 1 ..];
    if (std.mem.indexOfScalar(u8, ext, ':')) |p| ext = ext[0..p];
    for (ext) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
    if (std.mem.indexOfScalar(u8, t, '/') == null and util.inList(&.{ "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "rb", "pl", "php", "sh", "bash", "c", "h", "cpp", "java", "html", "htm", "css", "scss", "json", "xml", "yml", "yaml", "toml", "md", "txt", "csv", "pdf", "png", "jpg", "jpeg", "gif", "svg", "webp", "zip", "tar", "gz", "exe", "dll", "wasm", "mp3", "mp4" }, ext)) return false;
    return util.isAlnum(t[0]);
}
pub fn withScheme(s: []const u8) []const u8 {
    if (util.startsWithCi(s, "http://") or util.startsWithCi(s, "https://")) return s;
    return std.fmt.allocPrint(util.g_alloc, "https://{s}", .{s}) catch s;
}
pub fn isYoutube(url: []const u8) bool {
    const h = util.hostOf(url);
    return util.eqlCi(h, "youtube.com") or util.eqlCi(h, "www.youtube.com") or util.eqlCi(h, "m.youtube.com") or util.eqlCi(h, "youtu.be") or util.eqlCi(h, "www.youtu.be");
}
pub fn youtubeFetch(url: []const u8) ?[]const u8 {
    if (!isYoutube(url)) return null;
    const enc = util.percentEncode(url, false) catch return null;
    const u = std.fmt.allocPrint(util.g_alloc, "https://www.youtube.com/oembed?url={s}&format=json", .{enc}) catch return null;
    const body = fetch.getBody(u) orelse return null;
    const title = util.jsonField(body, "title") orelse return null;
    if (util.jsonField(body, "author_name")) |a| {
        return std.fmt.allocPrint(util.g_alloc, "{s}\nby {s}", .{ title, a }) catch null;
    }
    return title;
}

pub fn addResult(list: *List(util.Res), title: []const u8, url: []const u8, snippet: []const u8, weight: f32, rank: usize) !void {
    const key = try util.normKey(url);
    for (list.items) |*r| {
        if (std.mem.eql(u8, r.key, key)) {
            r.score += weight / @as(f32, @floatFromInt(60 + rank));
            if (snippet.len > r.snippet.len) r.snippet = snippet;
            return;
        }
    }
    try list.append(util.g_alloc, .{
        .title = title,
        .url = url,
        .snippet = snippet,
        .key = key,
        .score = weight / @as(f32, @floatFromInt(60 + rank)),
    });
}
pub fn cleanSnippet(raw_html: []const u8) ![]const u8 {
    var txt = try html.stripInline(raw_html);
    if (std.mem.indexOfScalar(u8, txt, '&') != null) txt = try html.stripInline(txt);
    const head_n = @min(txt.len, 40);
    if (util.indexOfCi(txt, " ago ", 0)) |m| {
        if (m <= head_n) {
            const rest = util.trim(txt[m + 5 ..]);
            if (rest.len > 0 and rest[0] == '-') {
                txt = util.trim(rest[1..]);
            } else if (std.mem.startsWith(u8, rest, "\u{2013}")) {
                txt = util.trim(rest[3..]);
            }
        }
    }
    if (std.mem.indexOf(u8, txt[0..@min(txt.len, 34)], " - ")) |m| {
        var has_digit = false;
        for (txt[0..m]) |c| {
            if (c >= '0' and c <= '9') has_digit = true;
        }
        if (has_digit) txt = util.trim(txt[m + 3 ..]);
    }
    return util.truncateWords(txt, 280);
}

pub fn citeUrl(inner: []const u8) ?[]const u8 {
    const c0 = util.indexOfCi(inner, "<cite", 0) orelse return null;
    const gt = std.mem.indexOfScalar(u8, inner[c0..], '>') orelse return null;
    const c1 = util.indexOfCi(inner, "</cite>", c0 + gt) orelse return null;
    const txt = html.stripInline(inner[c0 + gt + 1 .. c1]) catch return null;
    var out: List(u8) = .empty;
    var it = std.mem.splitSequence(u8, txt, "›");
    var first = true;
    while (it.next()) |part_raw| {
        const part = util.trim(part_raw);
        if (part.len == 0) continue;
        if (first) {
            first = false;
            if (!util.startsWithCi(part, "http")) out.appendSlice(util.g_alloc, "https://") catch return null;
            for (part) |c| {
                if (c != ' ') out.append(util.g_alloc, util.lower(c)) catch return null;
            }
        } else {
            if (std.mem.endsWith(u8, part, "…")) continue;
            out.append(util.g_alloc, '/') catch return null;
            out.appendSlice(util.g_alloc, util.percentEncode(part, true) catch return null) catch return null;
        }
    }
    if (out.items.len == 0) return null;
    return out.items;
}

pub fn parseBrave(body: []const u8, results: *List(util.Res)) !void {
    const Cand = struct { go_url: []const u8, title: []const u8, inner: []const u8, a_end: usize };
    var cands: List(Cand) = .empty;
    var pos: usize = 0;
    while (util.indexOfCi(body, "/go/v1/", pos)) |m| {
        pos = m + 7;
        if (cands.items.len >= 6) break;
        const tok_end = std.mem.indexOfScalar(u8, body[m..], '"') orelse continue;
        const go_url = try std.fmt.allocPrint(util.g_alloc, "https://search.brave.com{s}", .{body[m..][0..tok_end]});
        const a_start = util.lastIndexOf(body, "<a ", m) orelse continue;
        const a_end = util.indexOfCi(body, "</a>", tok_end + m) orelse continue;
        const inner = body[a_start..a_end];
        var title: []const u8 = "";
        if (util.indexOfCi(inner, "class=\"title", 0)) |tp| {
            if (util.indexOfCi(inner, "title=\"", tp)) |vp| {
                const vs = vp + 7;
                if (std.mem.indexOfScalar(u8, inner[vs..], '"')) |ve| {
                    title = try html.stripInline(inner[vs..][0..ve]);
                }
            }
        }
        if (title.len == 0) continue;
        try cands.append(util.g_alloc, .{ .go_url = go_url, .title = title, .inner = inner, .a_end = a_end });
    }
    if (cands.items.len == 0) return;
    const slots = try util.g_alloc.alloc(fetch.ParallelSlot, 6);
    for (cands.items, 0..) |c, i| slots[i] = .{ .url = c.go_url, .kind = .redirect };
    fetch.fetchMany(slots[0..cands.items.len]);
    fetch.waitMany(slots[0..cands.items.len]);
    for (cands.items, 0..) |c, rank| {
        const resolved: ?[]const u8 = if (fetch.slotDone(&slots[rank])) slots[rank].location else null;
        const url = resolved orelse citeUrl(c.inner) orelse c.go_url;
        const seg_end = @min(body.len, c.a_end + 1600);
        const snippet = try cleanSnippet(body[c.a_end + 4 .. seg_end]);
        try addResult(results, c.title, url, snippet, 1.0, rank);
    }
}

pub const WikiHit = struct { index: u32, title: []const u8, extract: []const u8 };
fn byWikiIndex(_: void, a: WikiHit, b: WikiHit) bool {
    return a.index < b.index;
}
pub fn parseWiki(body: []const u8, results: *List(util.Res)) !void {
    var hits: List(WikiHit) = .empty;
    var pos: usize = 0;
    while (hits.items.len < 5) {
        const tm = (std.mem.indexOf(u8, body[pos..], "\"title\":\"") orelse break) + pos;
        const tr = try util.jsonStringAt(body, tm + 9);
        const window_end = @min(body.len, tr.end + 64);
        const im = std.mem.indexOf(u8, body[tr.end..window_end], "\"index\":") orelse break;
        const num_start = tr.end + im + 8;
        var num_end = num_start;
        while (num_end < body.len and body[num_end] >= '0' and body[num_end] <= '9') num_end += 1;
        const idx = std.fmt.parseInt(u32, body[num_start..num_end], 10) catch 0;
        const em = std.mem.indexOf(u8, body[num_end..], "\"extract\":\"") orelse break;
        const er = try util.jsonStringAt(body, num_end + em + 11);
        try hits.append(util.g_alloc, .{ .index = idx, .title = tr.val, .extract = er.val });
        pos = er.end;
    }
    std.mem.sort(WikiHit, hits.items, {}, byWikiIndex);
    for (hits.items, 0..) |h, rank| {
        const path = try util.percentEncode(h.title, true);
        const url = try std.fmt.allocPrint(util.g_alloc, "https://en.wikipedia.org/wiki/{s}", .{path});
        const snippet = util.truncateWords(try html.stripCitations(try util.collapseWs(h.extract)), 280);
        try addResult(results, h.title, url, snippet, 0.75, rank);
    }
}

pub fn parseMarginalia(body: []const u8, results: *List(util.Res)) !void {
    const Resp = struct {
        results: []const struct {
            url: []const u8,
            title: []const u8,
            description: []const u8 = "",
        },
    };
    const parsed = try std.json.parseFromSlice(Resp, util.g_alloc, body, .{ .ignore_unknown_fields = true });
    for (parsed.value.results, 0..) |r, rank| {
        if (r.title.len == 0 or !util.startsWithCi(r.url, "http")) continue;
        const snippet = util.truncateWords(try util.collapseWs(r.description), 280);
        try addResult(results, r.title, r.url, snippet, 0.8, rank);
    }
}

pub fn parseDDG(body: []const u8, results: *List(util.Res)) !void {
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
        const url = util.percentDecode(raw) catch continue;
        if (!util.startsWithCi(url, "http")) continue;
        const gt = std.mem.indexOfScalar(u8, body[m..], '>') orelse continue;
        const t_start = m + gt + 1;
        const a_end = util.indexOfCi(body, "</a>", t_start) orelse continue;
        const title = try html.stripInline(body[t_start..a_end]);
        if (title.len == 0) continue;
        const win_end = @min(body.len, a_end + 1600);
        const win = body[a_end + 4 .. win_end];
        var snippet: []const u8 = "";
        if (util.indexOfCi(win, "result-snippet", 0) orelse util.indexOfCi(win, "result__snippet", 0)) |sp| {
            const g2 = std.mem.indexOfScalar(u8, win[sp..], '>') orelse continue;
            const s_start = sp + g2 + 1;
            const s_end = (util.indexOfCi(win, "</td>", s_start) orelse util.indexOfCi(win, "</a>", s_start) orelse win.len);
            snippet = try cleanSnippet(win[s_start..s_end]);
        } else {
            snippet = try cleanSnippet(win[0..@min(win.len, 600)]);
        }
        try addResult(results, title, url, snippet, 1.05, added);
        added += 1;
    }
}

pub fn parseMargHtml(body: []const u8, results: *List(util.Res)) !void {
    var pos: usize = 0;
    var added: usize = 0;
    while (added < 8) {
        const m = util.indexOfCi(body, "<h2", pos) orelse break;
        const a_start = util.indexOfCi(body, "<a ", m) orelse break;
        if (a_start > m + 600) {
            pos = m + 3;
            continue;
        }
        const hs = util.indexOfCi(body, "href=\"", a_start) orelse break;
        const url_start = hs + 6;
        const url_end = std.mem.indexOfScalar(u8, body[url_start..], '"') orelse break;
        const url = body[url_start..][0..url_end];
        const a_end_open = std.mem.indexOfScalar(u8, body[a_start..], '>') orelse break;
        const t_start = a_start + a_end_open + 1;
        const a_end = util.indexOfCi(body, "</a>", t_start) orelse break;
        pos = a_end + 4;
        if (util.indexOfCi(body[a_start..t_start], "rel=\"noopener", 0) == null) continue;
        if (util.eqlCi(util.hostOf(url), "search.marginalia.nu")) continue;
        if (!util.startsWithCi(url, "http")) continue;
        const title = try html.stripInline(body[t_start..a_end]);
        if (title.len == 0) continue;
        var snippet: []const u8 = "";
        const win_end = @min(body.len, a_end + 3000);
        const win = body[a_end + 4 .. win_end];
        if (util.indexOfCi(win, "<p", 0)) |pp| {
            if (std.mem.indexOfScalar(u8, win[pp..], '>')) |g2| {
                const s_start = pp + g2 + 1;
                const s_end = util.indexOfCi(win, "</p>", s_start) orelse win.len;
                snippet = try cleanSnippet(win[s_start..s_end]);
            }
        }
        try addResult(results, title, url, snippet, 0.85, added);
        added += 1;
    }
}
