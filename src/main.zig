const std = @import("std");
const List = std.ArrayList;
const docsmod = @import("docs.zig");
const extract = @import("extract.zig");
const fetch = @import("fetch.zig");
const html = @import("html.zig");
const pdf = @import("pdf.zig");
const sources = @import("sources.zig");
const util = @import("util.zig");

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

var g_color: bool = false;
fn cBold() []const u8 {
    return if (g_color) "\x1b[1m" else "";
}
fn cDim() []const u8 {
    return if (g_color) "\x1b[2m" else "";
}
fn cReset() []const u8 {
    return if (g_color) "\x1b[0m" else "";
}

fn byScore(_: void, a: util.Res, b: util.Res) bool {
    return a.score > b.score;
}
fn sortDescByVersion(items: []util.Res) void {
    for (items, 0..) |rv, i| {
        var j = i;
        while (j > 0) : (j -= 1) {
            if (util.verOrd(util.versionParts(items[j - 1].url), util.versionParts(rv.url)) != .lt) break;
            items[j] = items[j - 1];
        }
        items[j] = rv;
    }
}

const Mode = enum { search, docs, research };

fn bySentScore(_: void, a: extract.Sent, b: extract.Sent) bool {
    return a.score > b.score;
}

fn upsertPerSource(list: *List(extract.Sent), doc_res_idx: []const usize, s: extract.Sent) !void {
    for (list.items) |*e| {
        if (doc_res_idx[e.doc] == doc_res_idx[s.doc]) {
            if (s.score > e.score) e.* = s;
            return;
        }
    }
    try list.append(util.g_alloc, s);
}

fn fetchParse(url: []const u8, extra: []const std.http.Header, parser: *const fn ([]const u8, *List(util.Res)) anyerror!void, results: *List(util.Res)) u32 {
    const f = (fetch.fetchH(url, extra) catch null) orelse return 0;
    if (fetch.statusOk(f.status)) parser(f.body, results) catch {};
    return @backingInt(f.status);
}
fn getParse(url: []const u8, parser: *const fn ([]const u8, *List(util.Res)) anyerror!void, results: *List(util.Res)) u32 {
    return fetchParse(url, &.{.{ .name = "Accept", .value = util.ACCEPT }}, parser, results);
}
fn searchSrc(comptime template: []const u8, arg: []const u8, parser: *const fn ([]const u8, *List(util.Res)) anyerror!void, results: *List(util.Res)) !u32 {
    const u = try std.fmt.allocPrint(util.g_alloc, template, .{arg});
    return getParse(u, parser, results);
}
const accept_extra: [1]std.http.Header = .{.{ .name = "Accept", .value = util.ACCEPT }};
fn applyFetched(slot: *fetch.ParallelSlot, parser: *const fn ([]const u8, *List(util.Res)) anyerror!void, results: *List(util.Res)) u32 {
    if (!fetch.slotDone(slot)) return 0;
    const st = slot.status orelse return 0;
    if (fetch.statusOk(st)) {
        util.g_any_ok.store(true, .release);
        parser(slot.body, results) catch {};
    }
    return @backingInt(st);
}
fn braveWorker(body: []const u8, out_results: *List(util.Res)) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    util.g_alloc = arena.allocator();
    sources.parseBrave(body, out_results) catch {};
}
fn postProcessPage(slot: *fetch.ParallelSlot) void {
    const st = slot.status orelse return;
    if (!fetch.statusOk(st) or slot.body.len == 0) return;
    if (pageFromBody(slot.body)) |p| {
        slot.page_title = p.title;
        slot.page_text = p.text;
        slot.page_ok = true;
    }
}
fn slotBody(slot: *fetch.ParallelSlot) ?[]const u8 {
    const st = slot.status orelse return null;
    if (!fetch.statusOk(st)) return null;
    return slot.body;
}
fn termMatchesUrlOrTitle(r: util.Res, terms: []const []const u8, skip: []const u8) bool {
    for (terms) |t| {
        if (t.len < 4 or util.eqlCi(t, skip)) continue;
        if (util.containsCi(util.urlNoScheme(r.url), t) or util.containsCi(r.title, t)) return true;
    }
    return false;
}
fn runSearch(out: *std.Io.Writer.Allocating, query: []const u8, mode: Mode, eco_name: ?[]const u8) !bool {
    var results: List(util.Res) = .empty;
    const enc = try util.percentEncode(query, false);
    var docs_q_url: ?[]const u8 = null;
    if (mode == .docs and util.extractVersion(query) == null and !util.containsCi(query, "documentation")) {
        const dq = try std.mem.concat(util.g_alloc, u8, &.{ query, " documentation" });
        const enc_dq = try util.percentEncode(dq, false);
        docs_q_url = try std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc_dq});
    }
    var wiki_url: ?[]const u8 = null;
    if (mode != .docs) {
        var wiki_q: []const u8 = query;
        if (query.len > 60) {
            const st = extract.shortQueryTerms(query) catch &.{};
            if (st.len > 0) wiki_q = std.mem.join(util.g_alloc, " ", st[0..@min(st.len, 3)]) catch query;
        }
        const enc_wiki = try util.percentEncode(wiki_q, false);
        wiki_url = try std.fmt.allocPrint(util.g_alloc, "https://en.wikipedia.org/w/api.php?action=query&generator=search&gsrsearch={s}&gsrlimit=5&prop=extracts&exintro=1&explaintext=1&format=json", .{enc_wiki});
    }
    var marg_api_url: ?[]const u8 = null;
    var marg_api_extra: []const std.http.Header = &.{};
    if (util.g_marg_explicit) {
        marg_api_url = try std.fmt.allocPrint(util.g_alloc, "https://api2.marginalia-search.com/search?query={s}&count=10", .{enc});
        const arr = try util.g_alloc.alloc(std.http.Header, 2);
        arr[0] = .{ .name = "API-Key", .value = util.g_marg_key };
        arr[1] = .{ .name = "Accept", .value = "application/json" };
        marg_api_extra = arr;
    }
    var short_url: ?[]const u8 = null;
    if (query.len > 60) {
        const st = extract.shortQueryTerms(query) catch &.{};
        if (st.len > 0) {
            const short_q = std.mem.join(util.g_alloc, " ", st) catch query;
            if (!std.mem.eql(u8, short_q, query)) {
                const enc2 = util.percentEncode(short_q, false) catch query;
                short_url = std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc2}) catch query;
            }
        }
    }
    var llms_slots: ?[]fetch.ParallelSlot = null;
    var llms_host: ?[]const u8 = null;
    if (mode == .docs and util.extractVersion(query) == null and eco_name != null) {
        if (docsmod.knownEcoHost(eco_name.?)) |kh| {
            llms_host = kh;
            const ls = try util.g_alloc.alloc(fetch.ParallelSlot, 2);
            ls[0] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://{s}/llms-full.txt", .{kh}), .extra = &accept_extra };
            ls[1] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://{s}/llms.txt", .{kh}), .extra = &accept_extra };
            fetch.fetchMany(ls);
            llms_slots = ls;
        }
    }
    var site_url: ?[]const u8 = null;
    if (mode == .docs and eco_name != null) {
        if (docsmod.knownEcoHost(eco_name.?)) |kh| {
            const q2 = try std.fmt.allocPrint(util.g_alloc, "site:{s} {s}", .{ kh, query });
            const e2 = try util.percentEncode(q2, false);
            site_url = try std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{e2});
        }
    }
    const slots = try util.g_alloc.alloc(fetch.ParallelSlot, 8);
    var nslots: usize = 0;
    const i_brave = nslots;
    slots[nslots] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://search.brave.com/search?q={s}&source=web", .{enc}), .extra = &accept_extra };
    nslots += 1;
    const i_lite = nslots;
    slots[nslots] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc}), .extra = &accept_extra };
    nslots += 1;
    var i_docsq: ?usize = null;
    if (docs_q_url) |u| {
        i_docsq = nslots;
        slots[nslots] = .{ .url = u, .extra = &accept_extra };
        nslots += 1;
    }
    const i_marg = nslots;
    slots[nslots] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://search.marginalia.nu/search?query={s}", .{enc}), .extra = &accept_extra };
    nslots += 1;
    var i_margapi: ?usize = null;
    if (marg_api_url) |u| {
        i_margapi = nslots;
        slots[nslots] = .{ .url = u, .extra = marg_api_extra };
        nslots += 1;
    }
    var i_wiki: ?usize = null;
    if (wiki_url) |u| {
        i_wiki = nslots;
        slots[nslots] = .{ .url = u, .extra = &accept_extra };
        nslots += 1;
    }
    var i_short: ?usize = null;
    if (short_url) |u| {
        i_short = nslots;
        slots[nslots] = .{ .url = u, .extra = &accept_extra };
        nslots += 1;
    }
    var i_site: ?usize = null;
    if (site_url) |u| {
        i_site = nslots;
        slots[nslots] = .{ .url = u, .extra = &accept_extra };
        nslots += 1;
    }
    fetch.fetchMany(slots[0..nslots]);
    fetch.waitOne(&slots[i_brave]);
    var brave_th: ?std.Thread = null;
    var brave_res: List(util.Res) = .empty;
    if (slots[i_brave].status) |st| {
        if (fetch.statusOk(st) and slots[i_brave].body.len > 0) {
            util.g_any_ok.store(true, .release);
            brave_th = std.Thread.spawn(.{}, braveWorker, .{ slots[i_brave].body, &brave_res }) catch null;
        }
    }
    fetch.waitMany(slots[0..nslots]);
    if (brave_th) |th| {
        th.join();
        for (brave_res.items) |br| try results.append(util.g_alloc, br);
    } else _ = applyFetched(&slots[i_brave], sources.parseBrave, &results);
    {
        const before = results.items.len;
        const lite_200 = applyFetched(&slots[i_lite], sources.parseDDG, &results) == 200;
        if (lite_200 and results.items.len == before) {
            _ = try searchSrc("https://html.duckduckgo.com/html/?q={s}", enc, sources.parseDDG, &results);
        }
        if (results.items.len == before or query.len > 60) {
            if (i_short) |i| {
                _ = applyFetched(&slots[i], sources.parseDDG, &results);
            } else {
                const short_terms = extract.shortQueryTerms(query) catch &.{};
                if (short_terms.len > 0) {
                    const short_q = std.mem.join(util.g_alloc, " ", short_terms) catch query;
                    if (!std.mem.eql(u8, short_q, query)) {
                        const enc2 = util.percentEncode(short_q, false) catch query;
                        const u_short = std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{enc2}) catch query;
                        _ = getParse(u_short, sources.parseDDG, &results);
                    }
                }
            }
        }
    }
    if (i_docsq) |i| _ = applyFetched(&slots[i], sources.parseDDG, &results);
    _ = applyFetched(&slots[i_marg], sources.parseMargHtml, &results);
    if (i_margapi) |i| _ = applyFetched(&slots[i], sources.parseMarginalia, &results);
    if (i_wiki) |i| _ = applyFetched(&slots[i], sources.parseWiki, &results);
    const terms = if (query.len > 60) (extract.shortQueryTerms(query) catch try extract.queryTerms(query)) else try extract.queryTerms(query);
    const content_terms: usize = blk: {
        var c: usize = 0;
        for (terms) |t| {
            if (!extract.isShapeWord(t)) c += 1;
        }
        break :blk c;
    };
    const need_digit = extract.queryNeedsDigit(query);
    const local_query = mode == .search and (util.containsCi(query, "near me") or util.containsCi(query, "nearby"));
    const current_val = extract.maxYearIn(query) == 0 and (util.containsCi(query, "population") or util.containsCi(query, "price") or util.containsCi(query, "cost") or util.containsCi(query, "today") or util.containsCi(query, "current") or util.containsCi(query, "latest"));
    const min_hits: usize = blk: {
        const base: usize = if (content_terms < 2) 1 else @max(2, (content_terms + 1) / 2);
        const last_intent = terms.len > 0 and util.anyInList(terms[terms.len - 1 ..], &.{ "example", "examples", "syntax", "definition", "meaning", "code" });
        break :blk if ((need_digit or last_intent) and base > 2) base - 1 else base;
    };
    const why_how = blk: {
        const fwq = sources.firstWord(util.trim(query)).word;
        if (util.eqlCi(fwq, "why") or util.eqlCi(fwq, "how")) break :blk true;
        break :blk query.len > 60 and (util.containsCi(query, " why ") or util.containsCi(query, " how do") or util.containsCi(query, " how to") or util.containsCi(query, " how can"));
    };
    const date_ask = blk: {
        const fwq = sources.firstWord(util.trim(query));
        if (util.eqlCi(fwq.word, "when")) {
            const sw = sources.firstWord(fwq.rest).word;
            if (util.inList(&.{ "was", "were", "did", "does", "is", "will", "can" }, sw)) break :blk true;
        }
        break :blk util.containsCi(query, "what year") or util.containsCi(query, "release date");
    };
    if (mode == .docs and eco_name != null) {
        const seed = docsmod.inferEcoHost(&results, eco_name.?) orelse docsmod.knownEcoHost(eco_name.?);
        if (seed) |host| {
            var have = false;
            for (results.items) |r| {
                if (!docsmod.hostIsEco(util.hostOf(r.url), host)) continue;
                if (util.extractVersion(query)) |v| {
                    if (docsmod.urlHasVersion(r.url, v)) {
                        have = true;
                        break;
                    }
                    continue;
                }
                if (util.extractVersion(r.url) != null) continue;
                if (termMatchesUrlOrTitle(r, terms, eco_name.?)) have = true;
                if (have) break;
            }
            if (!have) {
                if (std.fmt.allocPrint(util.g_alloc, "site:{s} {s}", .{ host, query }) catch null) |q2| {
                    if (util.percentEncode(q2, false) catch null) |e2| {
                        if (std.fmt.allocPrint(util.g_alloc, "https://lite.duckduckgo.com/lite/?q={s}", .{e2}) catch null) |uu| {
                            if (i_site != null and std.mem.eql(u8, slots[i_site.?].url, uu)) {
                                _ = applyFetched(&slots[i_site.?], sources.parseDDG, &results);
                            } else {
                                _ = getParse(uu, sources.parseDDG, &results);
                            }
                        }
                    }
                }
            }
        }
    }
    const eco: ?[]const u8 = if (mode == .docs and eco_name != null) (docsmod.inferEcoHost(&results, eco_name.?) orelse docsmod.knownEcoHost(eco_name.?)) else null;
    var docs_ans: ?extract.Sent = null;
    var docs_ans_url: []const u8 = "";
    if (mode == .docs and util.extractVersion(query) == null) {
        if (eco) |host| {
            var use: []fetch.ParallelSlot = undefined;
            if (llms_host != null and llms_slots != null and util.eqlCi(llms_host.?, host)) {
                use = llms_slots.?;
            } else {
                const ps = try util.g_alloc.alloc(fetch.ParallelSlot, 2);
                ps[0] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://{s}/llms-full.txt", .{host}), .extra = &accept_extra };
                ps[1] = .{ .url = try std.fmt.allocPrint(util.g_alloc, "https://{s}/llms.txt", .{host}), .extra = &accept_extra };
                fetch.fetchMany(ps);
                use = ps;
            }
            var llms_terms_list: List([]const u8) = .empty;
            if (eco_name) |en| {
                for (terms) |t| {
                    if (!util.eqlCi(t, en)) try llms_terms_list.append(util.g_alloc, t);
                }
            }
            const llms_terms: []const []const u8 = if (llms_terms_list.items.len > 0) llms_terms_list.items else terms;
            const llms_min_hits: usize = if (llms_terms.len < 2) 1 else @max(2, (llms_terms.len + 1) / 2);
            for ([_][]const u8{ "/llms-full.txt", "/llms.txt" }, 0..) |path, pi| {
                _ = path;
                fetch.waitOneMs(&use[pi], 3_000);
                const u = use[pi].url;
                const body = slotBody(&use[pi]) orelse continue;
                if (body.len < 300) continue;
                const text = body[0..@min(body.len, 2_000_000)];
                if (extract.bestSentences(text, llms_terms, 2.0, llms_min_hits, false, why_how, need_digit, 0, current_val, date_ask, .{ 0, 0, 0 })) |ds| {
                    const llms_hits = if (llms_terms.len >= 3) @max(llms_min_hits, llms_terms.len - 1) else llms_min_hits;
                    if (ds.score > 2.5 and ds.hits >= llms_hits) {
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
            try out.writer.print("{s}Docs, latest version, verbatim from {s}{s}{s}{s}:\n{s}\n", .{ cBold(), cReset(), cDim(), docs_ans_url, cReset(), try util.collapseWs(d.text) });
            return true;
        }
        return false;
    }
    if (mode == .docs) docsmod.adjustDocsScores(&results, query, eco);
    std.mem.sort(util.Res, results.items, {}, byScore);
    var eco_stale = false;
    if (mode == .docs) {
        if (eco) |e| {
            var tier0: List(util.Res) = .empty;
            var tier0b: List(util.Res) = .empty;
            var tier1: List(util.Res) = .empty;
            var tier2: List(util.Res) = .empty;
            var rest: List(util.Res) = .empty;
            var stale: List(util.Res) = .empty;
            const req_v = util.extractVersion(query);
            var max_ver = [_]u32{ 0, 0, 0 };
            var max_ver_all = [_]u32{ 0, 0, 0 };
            for (results.items) |r| {
                const on_eco = docsmod.ecoUrlOk(r.url, e, query);
                for ([_][]const u8{ r.url, r.title, r.snippet }) |s| {
                    const vp = util.versionParts(s);
                    max_ver_all = util.verMax(max_ver_all, vp);
                    if (!on_eco) continue;
                    max_ver = util.verMax(max_ver, vp);
                }
            }
            if (req_v == null and (max_ver[0] != 0 or max_ver[1] != 0) and util.verOrd(max_ver, max_ver_all) == .lt) eco_stale = true;
            for (results.items) |r| {
                var topical = false;
                if (eco_name) |en| {
                    if (termMatchesUrlOrTitle(r, terms, en)) topical = true;
                }
                if (!docsmod.ecoUrlOk(r.url, e, query)) {
                    try rest.append(util.g_alloc, r);
                } else if (req_v) |v| {
                    if (docsmod.urlHasVersion(r.url, v)) {
                        try tier0.append(util.g_alloc, r);
                    } else {
                        try tier2.append(util.g_alloc, r);
                    }
                } else if (util.extractVersion(r.url) == null and topical) {
                    try tier0.append(util.g_alloc, r);
                } else if (util.extractVersion(r.url) == null) {
                    if (docsmod.isDocsishUrl(r.url)) {
                        try tier0b.append(util.g_alloc, r);
                    } else {
                        try rest.append(util.g_alloc, r);
                    }
                } else if (!topical) {
                    try rest.append(util.g_alloc, r);
                } else {
                    const vp = util.versionParts(r.url);
                    const is_stale = (max_ver_all[0] != 0 or max_ver_all[1] != 0) and util.verOrd(vp, max_ver_all) == .lt;
                    if (is_stale) {
                        try stale.append(util.g_alloc, r);
                    } else {
                        try tier1.append(util.g_alloc, r);
                    }
                }
            }
            sortDescByVersion(tier1.items);
            var front: List(util.Res) = .empty;
            try front.appendSlice(util.g_alloc, tier0.items);
            try front.appendSlice(util.g_alloc, tier0b.items);
            try front.appendSlice(util.g_alloc, tier1.items);
            try front.appendSlice(util.g_alloc, tier2.items);
            sortDescByVersion(stale.items);
            if (front.items.len == 0 and stale.items.len > 0) {
                try front.appendSlice(util.g_alloc, stale.items);
                try front.appendSlice(util.g_alloc, rest.items);
                results.items = front.items;
            } else if (front.items.len > 0 or stale.items.len > 0) {
                try front.appendSlice(util.g_alloc, rest.items);
                try front.appendSlice(util.g_alloc, stale.items);
                results.items = front.items;
            }
            if (req_v == null and tier0.items.len == 0 and (stale.items.len > 0 or tier1.items.len > 0)) {
                const stale_url = if (stale.items.len > 0) stale.items[0].url else tier1.items[0].url;
                if (util.extractVersion(stale_url)) |sv| {
                    const needle = std.fmt.allocPrint(util.g_alloc, "/{s}/", .{sv}) catch "";
                    const np_opt: ?usize = if (needle.len > 2) std.mem.indexOf(u8, stale_url, needle) else null;
                    if (np_opt) |np| {
                        const versionless = std.mem.concat(util.g_alloc, u8, &.{ stale_url[0 .. np + 1], stale_url[np + needle.len ..] }) catch "";
                        var probed_urls: [4][]const u8 = undefined;
                        var probe_n: usize = 0;
                        for ([_][]const u8{ versionless, "latest", "stable", "master" }) |seg| {
                            const probed = if (std.mem.startsWith(u8, seg, "http")) seg else std.mem.concat(util.g_alloc, u8, &.{ stale_url[0 .. np + 1], seg, stale_url[np + needle.len - 1 ..] }) catch continue;
                            if (probed.len == 0) continue;
                            probed_urls[probe_n] = probed;
                            probe_n += 1;
                        }
                        const probe_slots = try util.g_alloc.alloc(fetch.ParallelSlot, probe_n);
                        for (probed_urls[0..probe_n], 0..) |u, pi| probe_slots[pi] = .{ .url = u, .extra = &accept_extra, .post_process = postProcessPage };
                        fetch.fetchMany(probe_slots);
                        for (probed_urls[0..probe_n], 0..) |probed, pi| {
                            fetch.waitOneMs(&probe_slots[pi], 3_000);
                            const st = probe_slots[pi].status orelse continue;
                            util.g_last_fetch_status = @backingInt(st);
                            if (fetch.statusOk(st)) util.g_any_ok.store(true, .release);
                            if (!probe_slots[pi].page_ok) continue;
                            if (probe_slots[pi].page_text.len <= 200) continue;
                            var term_hits: usize = 0;
                            for (terms) |t| {
                                if (util.containsCi(probe_slots[pi].page_text, t)) term_hits += 1;
                            }
                            if (term_hits >= 2 or (terms.len < 2 and term_hits >= 1)) {
                                var front2: List(util.Res) = .empty;
                                try front2.append(util.g_alloc, .{ .title = if (stale.items.len > 0) stale.items[0].title else tier1.items[0].title, .url = probed, .snippet = "", .key = try util.normKey(probed), .score = 1e6 });
                                try front2.appendSlice(util.g_alloc, results.items);
                                results.items = front2.items;
                                break;
                            }
                        }
                    }
                }
            } else if (req_v != null and tier2.items.len > 0) {
                const rv = req_v.?;
                var last_topic: ?[]const u8 = null;
                var ti_rev = terms.len;
                while (ti_rev > 0) {
                    ti_rev -= 1;
                    const t = terms[ti_rev];
                    if (util.eqlCi(t, rv)) continue;
                    if (eco_name) |en| {
                        if (util.eqlCi(t, en)) continue;
                    }
                    last_topic = t;
                    break;
                }
                var tier0_has_topic = false;
                if (last_topic) |lt| {
                    for (tier0.items) |r0| {
                        if (util.containsCi(util.urlNoScheme(r0.url), lt) or util.containsCi(r0.title, lt) or util.containsCi(r0.snippet, lt)) {
                            tier0_has_topic = true;
                            break;
                        }
                    }
                }
                if (!tier0_has_topic) {
                    var probed_urls: [2][]const u8 = undefined;
                    var probed_titles: [2][]const u8 = undefined;
                    var probe_n: usize = 0;
                    for (tier2.items) |r2| {
                        if (probe_n >= 2) break;
                        const old_seg = docsmod.urlVersionSegment(r2.url) orelse continue;
                        const needle = std.fmt.allocPrint(util.g_alloc, "/{s}/", .{old_seg}) catch continue;
                        const np = std.mem.indexOf(u8, r2.url, needle) orelse continue;
                        const has_v = old_seg.len > 1 and (old_seg[0] == 'v' or old_seg[0] == 'V');
                        const repl = if (has_v and rv.len > 0 and rv[0] != 'v' and rv[0] != 'V')
                            std.fmt.allocPrint(util.g_alloc, "/v{s}/", .{rv}) catch continue
                        else
                            std.fmt.allocPrint(util.g_alloc, "/{s}/", .{rv}) catch continue;
                        const probed = std.mem.concat(util.g_alloc, u8, &.{ r2.url[0..np], repl, r2.url[np + needle.len ..] }) catch continue;
                        if (std.mem.eql(u8, probed, r2.url)) continue;
                        probed_urls[probe_n] = probed;
                        probed_titles[probe_n] = r2.title;
                        probe_n += 1;
                    }
                    if (probe_n > 0) {
                        const probe_slots = try util.g_alloc.alloc(fetch.ParallelSlot, probe_n);
                        for (probed_urls[0..probe_n], 0..) |u, pi| probe_slots[pi] = .{ .url = u, .extra = &accept_extra, .post_process = postProcessPage };
                        fetch.fetchMany(probe_slots);
                        for (probed_urls[0..probe_n], 0..) |probed, pi| {
                            fetch.waitOneMs(&probe_slots[pi], 3_000);
                            const st = probe_slots[pi].status orelse continue;
                            util.g_last_fetch_status = @backingInt(st);
                            if (fetch.statusOk(st)) util.g_any_ok.store(true, .release);
                            if (!probe_slots[pi].page_ok) continue;
                            if (probe_slots[pi].page_text.len <= 200) continue;
                            var topic_total: usize = 0;
                            var topic_hits: usize = 0;
                            for (terms) |t| {
                                if (util.eqlCi(t, rv)) continue;
                                if (eco_name) |en| {
                                    if (util.eqlCi(t, en)) continue;
                                }
                                topic_total += 1;
                                if (util.containsCi(probe_slots[pi].page_text, t)) topic_hits += 1;
                            }
                            if (topic_hits >= 2 or (topic_total < 2 and topic_hits >= 1)) {
                                var front2: List(util.Res) = .empty;
                                const ptitle = if (probe_slots[pi].page_title.len > 0) probe_slots[pi].page_title else probed_titles[pi];
                                try front2.append(util.g_alloc, .{ .title = ptitle, .url = probed, .snippet = "", .key = try util.normKey(probed), .score = 1e6 });
                                try front2.appendSlice(util.g_alloc, results.items);
                                results.items = front2.items;
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    if (mode != .docs and terms.len >= 3) {
        var distinct: List([]const u8) = .empty;
        for (terms) |t| {
            if (!extract.isDistinctTerm(t)) continue;
            try distinct.append(util.g_alloc, t);
        }
        if (distinct.items.len >= 2) {
            var kept: List(util.Res) = .empty;
            for (results.items) |r| {
                var title_ok = false;
                var snip_hits: usize = 0;
                for (distinct.items) |t| {
                    const stem_ok = t.len >= 6 and (util.containsCi(r.title, t[0..6]) or util.containsCi(r.url, t[0..6]) or util.containsCi(r.snippet, t[0..6]));
                    if (util.containsCi(r.title, t) or util.containsCi(r.url, t) or (t.len >= 6 and (util.containsCi(r.title, t[0..6]) or util.containsCi(r.url, t[0..6])))) title_ok = true;
                    if (util.containsCi(r.snippet, t) or stem_ok) snip_hits += 1;
                }
                if (title_ok or snip_hits >= 2) try kept.append(util.g_alloc, r);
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
        recent_year = @max(recent_year, extract.maxYearIn(r.title));
        recent_year = @max(recent_year, extract.maxYearIn(r.url));
        recent_year = @max(recent_year, extract.maxYearIn(r.snippet));
        for ([_][]const u8{ r.title, r.url, r.snippet }) |s| {
            const vp = util.versionParts(s);
            max_ver_pool = util.verMax(max_ver_pool, vp);
        }
    }
    var doc_texts: List([]const u8) = .empty;
    var doc_res_idx: List(usize) = .empty;
    var doc_is_snip: List(bool) = .empty;
    var seen_hosts: List([]const u8) = .empty;
    var fetched: usize = 0;
    const is_research = mode == .research;
    const eff_min_hits: usize = if (is_research and content_terms >= 2) @max(2, min_hits / 2) else if (is_research) @max(1, min_hits / 2) else min_hits;
    const fetch_cap: usize = if (is_research) 10 else 3;
    const host_cap: usize = if (is_research) 1 else 2;
    const pool = @min(results.items.len, if (is_research) @as(usize, 20) else @as(usize, 8));
    const page_slots = try util.g_alloc.alloc(fetch.ParallelSlot, 10);
    var do_fetch: [20]bool = @splat(false);
    var slot_of_idx: [20]usize = @splat(0);
    var npage_slots: usize = 0;
    for (results.items[0..pool], 0..) |r, idx| {
        const h = util.hostOf(r.url);
        var same_host: usize = 0;
        for (seen_hosts.items) |sh| {
            if (util.eqlCi(sh, h)) same_host += 1;
        }
        if (fetched < fetch_cap and same_host < host_cap) {
            try seen_hosts.append(util.g_alloc, h);
            fetched += 1;
            do_fetch[idx] = true;
            slot_of_idx[idx] = npage_slots;
            page_slots[npage_slots] = .{ .url = r.url, .extra = &accept_extra, .post_process = postProcessPage };
            npage_slots += 1;
        }
    }
    fetch.fetchMany(page_slots[0..npage_slots]);
    fetch.waitManyMs(page_slots[0..npage_slots], 4_000);
    for (results.items[0..pool], 0..) |r, idx| {
        var page_text: ?[]const u8 = null;
        if (do_fetch[idx]) {
            const slot = &page_slots[slot_of_idx[idx]];
            if (fetch.slotDone(slot)) {
                if (slot.status) |st| {
                    util.g_last_fetch_status = @backingInt(st);
                    if (fetch.statusOk(st)) {
                        util.g_any_ok.store(true, .release);
                        if (slot.page_ok and slot.page_text.len > 20) {
                            page_text = slot.page_text;
                        }
                    }
                }
            }
        }
        if (page_text) |t| {
            try doc_texts.append(util.g_alloc, t);
            try doc_res_idx.append(util.g_alloc, idx);
            try doc_is_snip.append(util.g_alloc, false);
        }
        if (r.snippet.len > 20) {
            try doc_texts.append(util.g_alloc, r.snippet);
            try doc_res_idx.append(util.g_alloc, idx);
            try doc_is_snip.append(util.g_alloc, true);
        }
    }
    var docs_terms_list: List([]const u8) = .empty;
    if (mode == .docs and eco_name != null) {
        const req_v_opt = util.extractVersion(query);
        for (terms) |t| {
            if (util.eqlCi(t, eco_name.?)) continue;
            if (req_v_opt) |rv| {
                if (util.eqlCi(t, rv)) continue;
            }
            try docs_terms_list.append(util.g_alloc, t);
        }
    }
    const docs_terms: []const []const u8 = docs_terms_list.items;
    var best: ?extract.Sent = null;
    var best_relaxed = false;
    var best_min_hits: usize = min_hits;
    var second: ?extract.Sent = null;
    var per_source: List(extract.Sent) = .empty;
    for (0..2) |pass| {
        if (pass == 1 and (best != null or mode != .docs or eco_stale)) break;
        const docs_relaxed = pass == 1;
        for (doc_texts.items, 0..) |text, di| {
            const ridx = doc_res_idx.items[di];
            const src_url = results.items[ridx].url;
            const on_official_docs = if (mode == .docs) (if (eco) |e| docsmod.ecoUrlOk(src_url, e, query) else docsmod.isDocsishUrl(src_url)) else false;
            if (mode == .docs and !eco_stale and !docs_relaxed) {
                if (!on_official_docs) continue;
                if (util.extractVersion(query)) |rv| {
                    if (docsmod.urlVersionSegment(src_url) != null and !docsmod.urlHasVersion(src_url, rv)) continue;
                }
            }
            if (mode == .docs and util.containsCi(src_url, "/src/") and std.mem.endsWith(u8, src_url, ".html")) continue;
            const use_terms: []const []const u8 = if (on_official_docs and docs_terms.len > 0) docs_terms else terms;
            var page_min_hits: usize = if (on_official_docs and docs_terms.len > 0) (if (use_terms.len < 2) 1 else @max(2, (use_terms.len + 1) / 2)) else eff_min_hits;
            if (on_official_docs and use_terms.len >= 2) {
                var all_prefix_in_ctx = true;
                const url_ns = util.urlNoScheme(src_url);
                for (use_terms[0 .. use_terms.len - 1]) |pt| {
                    if (!util.containsCi(results.items[ridx].title, pt) and !util.containsCi(url_ns, pt)) {
                        all_prefix_in_ctx = false;
                        break;
                    }
                }
                if (all_prefix_in_ctx) page_min_hits = 1;
            }
            const rank_bonus: f32 = if (ridx < 5) @as(f32, @floatFromInt(5 - ridx)) * 0.4 else 0;
            const title_bonus: f32 = blk: {
                var th: usize = 0;
                for (use_terms) |t| {
                    if (t.len >= 3 and extract.termHit(results.items[ridx].title, t) != null) th += 1;
                }
                break :blk if (use_terms.len > 0) @as(f32, @floatFromInt(th)) / @as(f32, @floatFromInt(use_terms.len)) * 1.5 else 0;
            };
            const bonus = rank_bonus + title_bonus - (if (doc_is_snip.items[di]) @as(f32, 0.6) else 0);
            if (extract.bestSentences(text, use_terms, bonus, page_min_hits, doc_is_snip.items[di], why_how, need_digit, recent_year, current_val, date_ask, max_ver_pool)) |s0| {
                var s = s0;
                if (s.text.len < 55) continue;
                s.doc = di;
                const hits_ok = s.hits >= page_min_hits or (use_terms.len == 2 and s.hits == 1 and s.pat) or (s.hits >= 1 and s.hits + 1 >= page_min_hits and page_min_hits <= 2 and s.spat) or (why_how and s.hits >= 1 and s.pat) or s.tail or s.won;
                const score_ok = if (is_research) s.score > 3.5 else s.score > 4.0;
                if (!score_ok or !hits_ok) continue;
                if (is_research) {
                    var ev_ok = true;
                    if (terms.len >= 3) {
                        const lt = terms[terms.len - 1];
                        if (extract.isDistinctTerm(lt) and !extract.isShapeWord(lt) and extract.lastTermMissing(s.text, lt)) ev_ok = false;
                    }
                    if (ev_ok) try upsertPerSource(&per_source, doc_res_idx.items, s);
                }
                if (best == null or s.score > best.?.score) {
                    if (best) |old| {
                        if (doc_res_idx.items[old.doc] != ridx) second = old;
                    }
                    best = s;
                    best_relaxed = docs_relaxed;
                    best_min_hits = page_min_hits;
                } else if (second == null or (ridx != doc_res_idx.items[best.?.doc] and s.score > second.?.score)) {
                    second = s;
                }
            }
        }
    }

    if (docs_ans) |d| {
        try out.writer.print("{s}Docs, latest version, verbatim from {s}{s}{s}{s}:\n{s}\n\n", .{ cBold(), cReset(), cDim(), docs_ans_url, cReset(), try util.collapseWs(d.text) });
    } else if (is_research) {
        if (per_source.items.len > 0) {
            std.mem.sort(extract.Sent, per_source.items, {}, bySentScore);
            try out.writer.print("{s}Research evidence, verbatim per source:{s}\n", .{ cBold(), cReset() });
            var printed: List([]const u8) = .empty;
            var shown_ev: usize = 0;
            for (per_source.items) |e| {
                if (shown_ev >= 6) break;
                const txt = try util.collapseWs(e.text);
                var dup = false;
                for (printed.items) |p| {
                    if (std.mem.eql(u8, p, txt) or util.containsCi(txt, p) or util.containsCi(p, txt)) dup = true;
                }
                if (dup) continue;
                try printed.append(util.g_alloc, txt);
                try out.writer.print("{s} {s}[{d}]{s}\n", .{ txt, cDim(), doc_res_idx.items[e.doc] + 1, cReset() });
                shown_ev += 1;
            }
            if (shown_ev > 0) try out.writer.print("\n", .{});
        }
    } else if (best) |b| {
        const docs_ok = blk: {
            if (mode != .docs or eco_stale or best_relaxed) break :blk true;
            const src_url = results.items[doc_res_idx.items[b.doc]].url;
            if (eco) |e| break :blk docsmod.ecoUrlOk(src_url, e, query);
            break :blk docsmod.isDocsishUrl(src_url);
        };
        const hits_ok = b.hits >= best_min_hits or (terms.len == 2 and b.hits == 1 and b.pat) or (b.hits >= 1 and b.hits + 1 >= best_min_hits and best_min_hits <= 2 and b.spat) or (why_how and b.hits >= 1 and b.pat) or b.tail or b.won;
        if (!local_query and (terms.len > 1 or b.pat or b.score > 6.0) and b.score > 4.0 and hits_ok and docs_ok) {
            var toks: List([]const u8) = .empty;
            try extract.salientTokens(b.text, terms, &toks);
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
                        if (util.containsCi(text, t)) hits += 1;
                    }
                    if (hits >= @max(2, toks.items.len / 2)) {
                        support += 1;
                        try counted.append(util.g_alloc, ridx);
                    }
                }
            }
            if (support > 0) {
                try out.writer.print("{s}Answer, verbatim (matching terms in {d} other source{s}):{s}\n", .{ cBold(), support, if (support == 1) "" else "s", cReset() });
            } else if (doc_res_idx.items[b.doc] == 0) {
                try out.writer.print("{s}Answer, verbatim from the top source:{s}\n", .{ cBold(), cReset() });
            } else {
                try out.writer.print("{s}Answer, verbatim from source [{d}]:{s}\n", .{ cBold(), doc_res_idx.items[b.doc] + 1, cReset() });
            }
            try out.writer.print("{s} {s}[{d}]{s}\n", .{ try util.collapseWs(b.text), cDim(), doc_res_idx.items[b.doc] + 1, cReset() });
            if (second) |s2| {
                if (s2.score > 4.0 and s2.hits >= min_hits and doc_res_idx.items[s2.doc] != doc_res_idx.items[b.doc] and extract.sharedLongTokens(b.text, s2.text) >= 2) {
                    try out.writer.print("{s} {s}[{d}]{s}\n", .{ try util.collapseWs(s2.text), cDim(), doc_res_idx.items[s2.doc] + 1, cReset() });
                }
            }
            try out.writer.print("\n", .{});
        }
    }
    const show = @min(results.items.len, if (is_research) @as(usize, 20) else @as(usize, 8));
    for (results.items[0..show], 0..) |r, i| {
        try out.writer.print("{d}. {s}{s}{s}: {s}{s}{s}\n", .{ i + 1, cBold(), r.title, cReset(), cDim(), util.hostOf(r.url), cReset() });
        if (r.snippet.len > 0) try out.writer.print("   {s}\n", .{r.snippet});
        try out.writer.print("   {s}{s}{s}\n", .{ cDim(), r.url, cReset() });
    }
    return true;
}

fn noResultsMsg(docs: bool) []const u8 {
    if (util.g_any_ok.load(.acquire)) return if (docs) "qany: no docs results found.\n" else "qany: no results found.\n";
    return if (docs) "qany: no docs results. All search sources unreachable or blocked\n" else "qany: no results. All search sources unreachable or blocked\n";
}
fn printFetchFail(out: *std.Io.Writer.Allocating, url: []const u8) !void {
    if (util.g_last_fetch_status >= 400) {
        try out.writer.print("qany: could not fetch {s} (HTTP {d})\n", .{ url, util.g_last_fetch_status });
    } else {
        try out.writer.print("qany: could not fetch {s}\n", .{url});
    }
}
const Page = struct { title: []const u8, text: []const u8 };
fn fetchPage(url: []const u8) ?Page {
    return fetchPageArchive(url, true);
}
fn waybackBody(url: []const u8) ?[]const u8 {
    const enc = util.percentEncode(url, false) catch return null;
    const avail_url = std.fmt.allocPrint(util.g_alloc, "https://archive.org/wayback/available?url={s}", .{enc}) catch return null;
    const av_body = fetch.getBody(avail_url) orelse return null;
    const ts = util.jsonField(av_body, "timestamp") orelse return null;
    const snap = std.fmt.allocPrint(util.g_alloc, "https://web.archive.org/web/{s}id_/{s}", .{ ts, url }) catch return null;
    const snap_body = fetch.getBody(snap) orelse return null;
    return if (snap_body.len > 0) snap_body else null;
}
fn pageFromBody(b: []const u8) ?Page {
    const head = b[0..@min(b.len, 4096)];
    if (std.mem.indexOf(u8, head, "%PDF-") != null) {
        return .{ .title = "", .text = pdf.pdfToText(b) orelse return null };
    }
    if (util.containsCi(head, "<html") or util.containsCi(head, "<!doctype") or util.containsCi(head, "<body")) {
        return .{ .title = html.titleOf(b) catch "", .text = html.bodyToText(b) catch return null };
    }
    if (std.mem.indexOfScalar(u8, head, 0) != null) return null;
    return .{ .title = "", .text = b };
}
fn isHtmlBody(b: []const u8) bool {
    const head = b[0..@min(b.len, 4096)];
    if (std.mem.indexOf(u8, head, "%PDF-") != null) return false;
    return util.containsCi(head, "<html") or util.containsCi(head, "<!doctype") or util.containsCi(head, "<body");
}
fn fetchPageArchive(url: []const u8, allow_archive: bool) ?Page {
    var body: ?[]const u8 = null;
    var from_archive = false;
    if ((fetch.get(url) catch null)) |f| {
        util.g_last_fetch_status = @backingInt(f.status);
        if (fetch.statusOk(f.status) and f.body.len > 0) body = f.body;
    }
    if (body == null and allow_archive) {
        if (waybackBody(url)) |wb| {
            body = wb;
            from_archive = true;
        }
    }
    const raw_body = body orelse return null;
    var page = pageFromBody(raw_body) orelse return null;
    if (!from_archive and allow_archive and isHtmlBody(raw_body) and util.trim(page.text).len < 50) {
        if (waybackBody(url)) |wb| {
            if (pageFromBody(wb)) |wp| {
                if (wp.text.len > page.text.len) page = wp;
            }
        }
    }
    return page;
}

fn runFetch(out: *std.Io.Writer.Allocating, url_raw: []const u8) !bool {
    const url = sources.withScheme(sources.urlishToken(url_raw));
    for ([_]*const fn ([]const u8) ?[]const u8{ sources.githubFetch, sources.redditFetch, sources.xFetch, sources.youtubeFetch }) |special| {
        if (special(url)) |text| {
            const shown = util.truncateWords(text, 20000);
            try out.writer.print("{s}\n", .{shown});
            if (shown.len < text.len) try out.writer.print("\n… [truncated]\n", .{});
            return true;
        }
    }
    if (sources.isYoutube(url)) return false;
    const p = fetchPage(url) orelse return false;
    if (util.trim(p.text).len == 0) return false;
    if (p.title.len > 0) try out.writer.print("{s}{s}{s}\n\n", .{ cBold(), p.title, cReset() });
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

fn updateCheckWorker(io: std.Io) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    util.g_alloc = arena.allocator();
    const rel = fetch.getAccept("https://api.github.com/repos/QexleOSS/qany/releases/latest", util.GH_JSON) catch return;
    if (!fetch.statusOk(rel.status)) return;
    const tag = util.jsonField(rel.body, "tag_name") orelse return;
    if (util.verOrd(util.versionParts(tag), util.versionParts(util.BUILD_VERSION)) != .gt) return;
    var ebuf: [256]u8 = undefined;
    var ew = std.Io.File.Writer.init(.stderr(), io, &ebuf);
    ew.interface.print("qany: {s} available. Update with npm i -g @qexle/qany@latest or by re-running install.sh/install.ps1\n", .{util.trim(tag)}) catch {};
    ew.interface.flush() catch {};
}

fn maybeNotifyUpdate(init: std.process.Init) ?std.Thread {
    if (std.mem.eql(u8, util.BUILD_VERSION, "dev")) return null;
    if (init.environ_map.get("CI") != null) return null;
    if (init.environ_map.get("QANY_NO_UPDATE_CHECK")) |v| {
        if (v.len > 0 and !util.eqlCi(v, "0") and !util.eqlCi(v, "false")) return null;
    }
    const io = init.io;
    if (!(std.Io.File.stderr().isTty(io) catch false)) return null;

    const exe_path = std.process.executablePathAlloc(io, util.g_alloc) catch return null;
    const now_s: i128 = @divTrunc(std.Io.Clock.now(.real, io).nanoseconds, 1_000_000_000);
    if (std.Io.Dir.openFileAbsolute(io, exe_path, .{})) |f| {
        defer f.close(io);
        if (f.stat(io)) |st| {
            const mt_s: i128 = @divTrunc(st.mtime.nanoseconds, 1_000_000_000);
            if (mt_s > 0 and mt_s <= now_s and now_s - mt_s < 86_400) return null;
            f.setTimestampsNow(io) catch {};
        } else |_| {}
    } else |_| {}

    return std.Thread.spawn(.{}, updateCheckWorker, .{io}) catch null;
}

fn run(init: std.process.Init) !u8 {
    util.g_alloc = init.arena.allocator();
    const io = init.io;
    util.g_client = .{ .allocator = util.g_alloc, .io = io };
    if (init.environ_map.get("MARGINALIA_API_KEY")) |k| {
        if (k.len > 0) {
            util.g_marg_key = k;
            util.g_marg_explicit = true;
        }
    }
    {
        const dumb = if (init.environ_map.get("TERM")) |t| util.eqlCi(t, "dumb") else false;
        g_color = init.environ_map.get("NO_COLOR") == null and !dumb and (std.Io.File.stdout().isTty(io) catch false);
    }
    const update_th = maybeNotifyUpdate(init);
    defer if (update_th) |th| th.join();

    var out = std.Io.Writer.Allocating.init(util.g_alloc);
    const all_args = try init.minimal.args.toSlice(util.g_alloc);
    const args = if (all_args.len > 0) all_args[1..] else all_args;
    var code: u8 = 0;
    if (args.len == 0) {
        try out.writer.print("{s}", .{usage});
    } else {
        const input = try std.mem.join(util.g_alloc, " ", args);
        var trimmed = util.trim(input);
        while (trimmed.len >= 2 and ((trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"') or (trimmed[0] == '\'' and trimmed[trimmed.len - 1] == '\''))) {
            trimmed = util.trim(trimmed[1 .. trimmed.len - 1]);
        }
        const fw = sources.firstWord(trimmed);
        var handled = true;
        if (trimmed.len == 0) {
            try out.writer.print("qany: no query\n{s}", .{usage});
            code = 2;
        } else if (util.eqlCi(fw.word, "help") or util.eqlCi(fw.word, "-h") or util.eqlCi(fw.word, "--help") or util.eqlCi(fw.word, "-help")) {
            try out.writer.print("{s}", .{usage});
        } else if (util.eqlCi(trimmed, "version") or util.eqlCi(fw.word, "--version") or util.eqlCi(fw.word, "-version") or util.eqlCi(fw.word, "-v")) {
            try out.writer.print("qany {s}\n", .{util.BUILD_VERSION});
        } else if (trimmed[0] == '-' and trimmed.len > 1 and (std.ascii.isAlphabetic(trimmed[1]) or (trimmed[1] == '-' and trimmed.len > 2 and std.ascii.isAlphabetic(trimmed[2])))) {
            try out.writer.print("qany: unknown option {s}\n{s}", .{ fw.word, usage });
            code = 2;
        } else if (util.eqlCi(fw.word, "fetch") or util.eqlCi(fw.word, "get") or util.eqlCi(fw.word, "open")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: fetch needs a URL\n{s}", .{usage});
                code = 2;
            } else {
                var url_tok: ?[]const u8 = null;
                var tok_it = std.mem.tokenizeAny(u8, fw.rest, " \t");
                while (tok_it.next()) |tok| {
                    const clean = sources.urlishToken(tok);
                    if (sources.looksLikeUrl(clean)) {
                        url_tok = clean;
                        break;
                    }
                }
                if (url_tok == null and std.mem.indexOfScalar(u8, fw.rest, ' ') == null) {
                    url_tok = sources.urlishToken(fw.rest);
                }
                if (url_tok) |u| {
                    if (!try runFetch(&out, u)) {
                        try printFetchFail(&out, u);
                        code = 1;
                    }
                } else {
                    try out.writer.print("qany: fetch needs a URL\n{s}", .{usage});
                    code = 2;
                }
            }
        } else if (util.eqlCi(fw.word, "search")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: search needs a query\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .search, null)) {
                try out.writer.print("{s}", .{noResultsMsg(false)});
                code = 1;
            }
        } else if (util.eqlCi(fw.word, "docs") or util.eqlCi(fw.word, "doc") or util.eqlCi(fw.word, "documentation")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: docs needs a topic, e.g. qany docs zig http client\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .docs, sources.firstWord(fw.rest).word)) {
                try out.writer.print("{s}", .{noResultsMsg(true)});
                code = 1;
            }
        } else if (util.eqlCi(fw.word, "research")) {
            if (fw.rest.len == 0) {
                try out.writer.print("qany: research needs a query\n{s}", .{usage});
                code = 2;
            } else if (!try runSearch(&out, fw.rest, .research, null)) {
                try out.writer.print("{s}", .{noResultsMsg(false)});
                code = 1;
            }
        } else if (sources.looksLikeUrl(trimmed)) {
            if (!try runFetch(&out, trimmed)) {
                try printFetchFail(&out, trimmed);
                code = 1;
            }
        } else if (sources.fetchVerbUrl(trimmed)) |u| {
            if (!try runFetch(&out, u)) {
                try printFetchFail(&out, u);
                code = 1;
            }
        } else if (sources.secondWord(trimmed)) |sw| blk: {
            if (util.eqlCi(sw.b, "docs") or util.eqlCi(sw.b, "documentation")) {
                const q = try std.fmt.allocPrint(util.g_alloc, "{s} {s}", .{ sw.a, sw.rest });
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
