const std = @import("std");
const List = std.ArrayList;
const util = @import("util.zig");

pub const PdfStream = struct { obj: u32, dict: []const u8, data: ?[]const u8 };
pub const CmapKey = struct { cmap: u32, code: u64, len: u8 };
pub const CmapInfo = struct { code_len: u8 = 1, max_len: u8 = 1, has_codespace: bool = false };
pub const TJItem = union(enum) { str: []const u8, num: f32 };
pub const CmapTok = union(enum) { hex: []const u8, lit: []const u8, arr: []const CmapTok };
pub const winansi_high = [_]u32{ 0x20AC, 0, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0, 0x17D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0, 0x17E, 0x178 };

pub fn isPdfWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == 0 or c == 12;
}
pub fn isPdfDelim(c: u8) bool {
    return isPdfWs(c) or c == '(' or c == ')' or c == '<' or c == '>' or c == '[' or c == ']' or c == '{' or c == '}' or c == '/' or c == '%';
}
pub fn pdfPackCode(bytes: []const u8) u64 {
    var v: u64 = 0;
    for (bytes) |b| v = (v << 8) | b;
    return v;
}
pub fn pdfParseUint(s: []const u8, start: usize) ?struct { v: u64, end: usize } {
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
pub fn pdfDictInt(dict: []const u8, key: []const u8) ?u64 {
    const p = std.mem.indexOf(u8, dict, key) orelse return null;
    const r = pdfParseUint(dict, p + key.len) orelse return null;
    return r.v;
}
pub fn pdfInflate(raw: []const u8, win: []u8) ?[]const u8 {
    var fr = std.Io.Reader.fixed(raw);
    var dec = std.compress.flate.Decompress.init(&fr, .zlib, win);
    var out: List(u8) = .empty;
    out.ensureTotalCapacity(util.g_alloc, @min(raw.len *| 3, 262_144)) catch {};
    var buf: [32768]u8 = undefined;
    while (true) {
        const n = dec.reader.readSliceShort(&buf) catch {
            return if (out.items.len > 0) out.items else null;
        };
        if (n == 0) break;
        out.appendSlice(util.g_alloc, buf[0..n]) catch return null;
        if (out.items.len > 16_000_000) return null;
    }
    return out.items;
}
pub fn pdfHexToBytes(hex: []const u8, out: *List(u8)) void {
    var hi: ?u32 = null;
    for (hex) |c| {
        const v = util.hexVal(c) orelse continue;
        if (hi) |h| {
            out.append(util.g_alloc, @intCast(h * 16 + v)) catch {};
            hi = null;
        } else hi = v;
    }
    if (hi) |h| out.append(util.g_alloc, @intCast(h << 4)) catch {};
}
pub fn pdfLiteralBytes(s: []const u8, start: usize) struct { bytes: []const u8, end: usize } {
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
                'n' => out.append(util.g_alloc, '\n') catch {},
                'r' => out.append(util.g_alloc, '\r') catch {},
                't' => out.append(util.g_alloc, '\t') catch {},
                'b' => out.append(util.g_alloc, 8) catch {},
                'f' => out.append(util.g_alloc, 12) catch {},
                '(', ')', '\\' => out.append(util.g_alloc, e) catch {},
                '0'...'7' => {
                    var v: u32 = e - '0';
                    var cnt: usize = 1;
                    while (cnt < 3 and i + 1 < s.len and s[i + 1] >= '0' and s[i + 1] <= '7') {
                        i += 1;
                        v = v * 8 + (s[i] - '0');
                        cnt += 1;
                    }
                    out.append(util.g_alloc, @intCast(v & 0xFF)) catch {};
                },
                '\n' => {},
                '\r' => {
                    if (i + 1 < s.len and s[i + 1] == '\n') i += 1;
                },
                else => out.append(util.g_alloc, e) catch {},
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
        out.append(util.g_alloc, c) catch {};
        i += 1;
    }
    return .{ .bytes = out.items, .end = i };
}
pub fn pdfUtf16ToUtf8(bytes: []const u8, out: *List(u8)) void {
    if (bytes.len == 1) {
        util.appendCp(out, bytes[0]) catch {};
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
        util.appendCp(out, cp) catch {};
    }
    if (i < bytes.len) util.appendCp(out, bytes[i]) catch {};
}
pub fn pdfDstText(tok: CmapTok, out: *List(u8)) void {
    switch (tok) {
        .hex => |b| pdfUtf16ToUtf8(b, out),
        .lit => |b| {
            if (b.len >= 2 and b[0] == 0xFE and b[1] == 0xFF) {
                pdfUtf16ToUtf8(b, out);
            } else {
                for (b) |c| util.appendCp(out, c) catch {};
            }
        },
        .arr => |items| {
            for (items) |it| pdfDstText(it, out);
        },
    }
}
pub fn pdfTokenizeCmap(s: []const u8) List(CmapTok) {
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
            out.append(util.g_alloc, .{ .hex = bs.items }) catch {};
            i += j + 1;
            continue;
        }
        if (c == '>') {
            i += 1;
            continue;
        }
        if (c == '(') {
            const r = pdfLiteralBytes(s, i);
            out.append(util.g_alloc, .{ .lit = r.bytes }) catch {};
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
                    items.append(util.g_alloc, .{ .hex = bs.items }) catch {};
                    i += j + 1;
                } else if (s[i] == '(') {
                    const r = pdfLiteralBytes(s, i);
                    items.append(util.g_alloc, .{ .lit = r.bytes }) catch {};
                    i = r.end;
                } else {
                    i += 1;
                }
            }
            if (i < s.len) i += 1;
            out.append(util.g_alloc, .{ .arr = items.items }) catch {};
            continue;
        }
        while (i < s.len and !isPdfDelim(s[i])) i += 1;
        if (i < s.len and isPdfDelim(s[i]) and !isPdfWs(s[i])) i += 1;
    }
    return out;
}
pub fn pdfSrcBytes(tok: CmapTok) ?[]const u8 {
    return switch (tok) {
        .hex => |b| b,
        .lit => |b| b,
        .arr => null,
    };
}
pub const FontWidths = struct { first: u32, vals: []const f32 };
pub const PdfFonts = struct {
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
                                    out.appendSlice(util.g_alloc, txt) catch {};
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
                out.append(util.g_alloc, ' ') catch {};
            } else if (b < 0x20) {
                continue;
            } else if (b >= 0x80 and b < 0xA0) {
                const cp = winansi_high[b - 0x80];
                if (cp != 0) util.appendCp(out, cp) catch {};
            } else {
                util.appendCp(out, b) catch {};
            }
        }
        return if (adv_ok) adv else null;
    }
};
pub const PdfSink = struct {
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
                if (lastc != '\n') self.out.append(util.g_alloc, '\n') catch {};
            } else if (font_size > 0 and lastc != ' ' and lastc != '\n') {
                if (self.last_advance) |la| {
                    const gap = self.cur_x - (self.last_frag_x + la);
                    if (gap > 0.3 * font_size) self.out.append(util.g_alloc, ' ') catch {};
                }
            }
        }
        self.out.appendSlice(util.g_alloc, scratch.items) catch {};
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
pub fn pdfFontWidths(body: []const u8, objects: *std.AutoHashMap(u32, []const u8)) ?FontWidths {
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
        if (std.fmt.parseFloat(f32, arr_body[j..k]) catch null) |fv| vals.append(util.g_alloc, fv) catch {};
        j = k;
    }
    if (vals.items.len == 0) return null;
    const first_v = pdfDictInt(body, "/FirstChar") orelse 0;
    return .{ .first = @intCast(first_v), .vals = vals.items };
}
pub fn pdfRefObjNum(s: []const u8, start: usize) ?u32 {
    const a = pdfParseUint(s, start) orelse return null;
    const b = pdfParseUint(s, a.end) orelse return null;
    var i = b.end;
    while (i < s.len and isPdfWs(s[i])) i += 1;
    if (i >= s.len or s[i] != 'R') return null;
    return @intCast(a.v);
}
pub fn pdfToUnicodeRef(body: []const u8, objects: *std.AutoHashMap(u32, []const u8)) ?u32 {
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
pub fn pdfToText(body: []const u8) ?[]const u8 {
    var objects = std.AutoHashMap(u32, []const u8).init(util.g_alloc);
    var bodies: List([]const u8) = .empty;
    var streams: List(PdfStream) = .empty;
    const win = util.g_alloc.alloc(u8, 65536) catch return null;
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
            const skip_stream = std.mem.indexOf(u8, dict, "/Image") != null or std.mem.indexOf(u8, dict, "FontFile") != null or std.mem.indexOf(u8, dict, "/XRef") != null;
            if (!skip_stream) {
                if (std.mem.indexOf(u8, dict, "FlateDecode") != null) {
                    data = pdfInflate(body[raw_start..raw_end], win);
                } else if (std.mem.indexOf(u8, dict, "/Filter") == null) {
                    data = body[raw_start..raw_end];
                }
            }
            streams.append(util.g_alloc, .{ .obj = num, .dict = dict, .data = data }) catch {};
            objects.put(num, dict) catch {};
            bodies.append(util.g_alloc, dict) catch {};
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
                                    hdr_nums.append(util.g_alloc, v) catch {};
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
                                    bodies.append(util.g_alloc, dec[s0..e0]) catch {};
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
            bodies.append(util.g_alloc, body[bstart..eend]) catch {};
            pos = eend + 6;
        } else break;
    }
    if (streams.items.len == 0) return null;
    var fonts = PdfFonts{
        .font_cmap = std.StringHashMap(u32).init(util.g_alloc),
        .entries = std.AutoHashMap(CmapKey, []const u8).init(util.g_alloc),
        .infos = std.AutoHashMap(u32, CmapInfo).init(util.g_alloc),
        .widths = std.StringHashMap(FontWidths).init(util.g_alloc),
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
                                    util.appendCp(&txt, cp + @as(u32, @intCast(code_v - lo_v))) catch {};
                                } else {
                                    var tmp: List(u8) = .empty;
                                    tmp.appendSlice(util.g_alloc, dst_b) catch {};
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
                        arr.append(util.g_alloc, .{ .str = r.bytes }) catch {};
                        i = r.end;
                    } else if (dec[i] == '<' and i + 1 < dec.len and dec[i + 1] != '<') {
                        const j = std.mem.indexOfScalar(u8, dec[i..], '>') orelse break;
                        var bs: List(u8) = .empty;
                        pdfHexToBytes(dec[i + 1 .. i + j], &bs);
                        arr.append(util.g_alloc, .{ .str = bs.items }) catch {};
                        i += j + 1;
                    } else if ((dec[i] >= '0' and dec[i] <= '9') or dec[i] == '-' or dec[i] == '+' or dec[i] == '.') {
                        var j = i;
                        while (j < dec.len and !isPdfDelim(dec[j])) j += 1;
                        if (std.fmt.parseFloat(f32, dec[i..j]) catch null) |fv| arr.append(util.g_alloc, .{ .num = fv }) catch {};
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
                if (std.fmt.parseFloat(f32, dec[i..j]) catch null) |fv| nums.append(util.g_alloc, fv) catch {};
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
            if (util.eqlCi(word, "Tf")) {
                if (last_name) |nm| font = nm;
                if (nums.items.len > 0) font_size = nums.items[nums.items.len - 1];
            } else if (util.eqlCi(word, "BT")) {
                sink.cur_x = 0;
                sink.cur_y = 0;
            } else if (util.eqlCi(word, "Td") or util.eqlCi(word, "TD")) {
                if (nums.items.len >= 2) {
                    sink.cur_x += nums.items[nums.items.len - 2];
                    sink.cur_y += nums.items[nums.items.len - 1];
                    sink.pending = true;
                }
            } else if (util.eqlCi(word, "Tm")) {
                if (nums.items.len >= 2) {
                    sink.cur_x = nums.items[nums.items.len - 2];
                    sink.cur_y = nums.items[nums.items.len - 1];
                    sink.pending = true;
                }
            } else if (util.eqlCi(word, "T*")) {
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
                                if (space_pending and scratch.items.len > 0 and scratch.items[scratch.items.len - 1] != ' ' and scratch.items[scratch.items.len - 1] != '\n') scratch.append(util.g_alloc, ' ') catch {};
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
    if (util.trim(sink.out.items).len == 0) return null;
    var cleaned: List(u8) = .empty;
    cleaned.ensureTotalCapacity(util.g_alloc, sink.out.items.len) catch {};
    var wrote_any = false;
    var blank_between = false;
    var ls: usize = 0;
    while (ls <= sink.out.items.len) {
        const le = std.mem.indexOfScalar(u8, sink.out.items[ls..], '\n');
        const lend = if (le) |r| ls + r else sink.out.items.len;
        const line = util.trim(sink.out.items[ls..lend]);
        if (line.len == 0) {
            if (wrote_any) blank_between = true;
        } else {
            if (wrote_any) {
                cleaned.append(util.g_alloc, '\n') catch {};
                if (blank_between) cleaned.append(util.g_alloc, '\n') catch {};
            }
            for (line) |ch| {
                if ((ch == ' ' or ch == '\t') and cleaned.items.len > 0 and cleaned.items[cleaned.items.len - 1] == ' ') continue;
                cleaned.append(util.g_alloc, if (ch == '\t') ' ' else ch) catch {};
            }
            wrote_any = true;
            blank_between = false;
        }
        if (le == null) break;
        ls = lend + 1;
    }
    if (util.trim(cleaned.items).len == 0) return null;
    return cleaned.items;
}
