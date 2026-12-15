const std = @import("std");
const List = std.ArrayList;
const util = @import("util.zig");

pub const stopwords = [_][]const u8{ "a", "an", "the", "of", "how", "what", "where", "when", "why", "who", "which", "whose", "whom", "did", "does", "do", "is", "are", "was", "were", "to", "in", "on", "for", "from", "with", "and", "or", "be", "been", "it", "its", "this", "that", "can", "i", "you", "me", "my", "about", "tell", "give", "please", "search", "find", "at", "by", "up", "we", "us", "vs", "no", "am", "as", "if", "so", "explained", "explain", "simply", "easily", "i'm", "im", "i've", "i'll", "let's" };
pub fn isStop(w: []const u8) bool {
    return util.inList(&stopwords, w);
}
pub const lt_intent_words = [_][]const u8{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost", "work", "works" };
pub const shape_words = [_][]const u8{ "explanation", "explain", "explained", "simply", "simple", "easily", "overview", "summary", "according", "science", "scientifically", "way", "ways", "evidence", "meaning", "definition", "detail", "details" };
pub fn isShapeWord(w: []const u8) bool {
    return util.inList(&lt_intent_words, w) or util.inList(&shape_words, w);
}
pub const distinct_exclude = [_][]const u8{ "systematic", "review", "evidence", "study", "studies", "research", "analysis", "effect", "effects", "benefit", "benefits", "result", "results" };
pub fn isDistinctTerm(t: []const u8) bool {
    if (t.len < 4 and !util.anyDigit(t)) return false;
    return !util.inList(&distinct_exclude, t);
}
pub fn lastTermMissing(text: []const u8, lt: []const u8) bool {
    return !util.allDigits(lt) and !util.inList(&lt_intent_words, lt) and termHit(text, lt) == null and !(lt.len >= 6 and util.containsCi(text, lt[0..6])) and fuzzyTermHit(text, lt) == null;
}
pub fn queryTerms(query: []const u8) ![][]const u8 {
    return queryTermsMax(query, 8);
}
pub fn queryTermsMax(query: []const u8, max_terms: usize) ![][]const u8 {
    var terms: List([]const u8) = .empty;
    var i: usize = 0;
    while (i < query.len and terms.items.len < max_terms) {
        while (i < query.len and !util.isAlnum(query[i]) and query[i] < 0x80 and query[i] != '\'' and query[i] != '-') i += 1;
        const start = i;
        while (i < query.len) {
            const ch = query[i];
            if (util.isAlnum(ch) or ch >= 0x80 or ch == '\'' or ch == '-') {
                i += 1;
            } else if (ch == '.' and i > start and i + 1 < query.len and query[i - 1] >= '0' and query[i - 1] <= '9' and query[i + 1] >= '0' and query[i + 1] <= '9') {
                i += 1;
            } else break;
        }
        if (i - start < 2 and !(i - start == 1 and query[start] >= '0' and query[start] <= '9')) continue;
        const w = util.trim(query[start..i]);
        if (isStop(w)) continue;
        var dup = false;
        for (terms.items) |t| {
            if (util.eqlCi(t, w)) dup = true;
        }
        if (!dup) try terms.append(util.g_alloc, w);
    }
    return terms.items;
}
pub fn shortQueryTerms(query: []const u8) ![][]const u8 {
    const generic = [_][]const u8{ "would", "could", "should", "shall", "will", "one", "make", "makes", "made", "get", "gets", "got", "use", "uses", "using", "used", "want", "wants", "need", "needs", "know", "like", "way", "thing", "things", "doesnt", "dont", "cant", "wont", "isnt", "arent", "really", "just", "much", "many", "also", "via", "per", "keep", "keeps", "getting", "even", "still", "already", "after", "before", "fix", "explain", "help", "building", "build", "handle", "handling", "implement", "implementing", "create", "creating", "difference", "differences", "between", "beginner", "beginners", "including", "each" };
    var out: List([]const u8) = .empty;
    for (try queryTermsMax(query, 24)) |t| {
        if (out.items.len >= 8) break;
        var drop = false;
        for (generic) |g| {
            if (util.eqlCi(t, g)) drop = true;
        }
        if (!drop) try out.append(util.g_alloc, t);
    }
    return out.items;
}
pub const Sent = struct { score: f32, text: []const u8, doc: usize, hits: usize = 0, pat: bool = false, tail: bool = false, spat: bool = false, won: bool = false };
pub fn termHit(hay: []const u8, needle: []const u8) ?usize {
    return termHitFrom(hay, needle, 0);
}
pub fn termHitFrom(hay: []const u8, needle: []const u8, start_pos: usize) ?usize {
    var pos: usize = start_pos;
    while (util.indexOfCi(hay, needle, pos)) |m| {
        const end_ok = m + needle.len >= hay.len or !util.isAlnum(hay[m + needle.len]) or (hay[m + needle.len] >= 'A' and hay[m + needle.len] <= 'Z');
        if ((m == 0 or !util.isAlnum(hay[m - 1])) and end_ok) return m;
        pos = m + 1;
    }
    return null;
}
pub const ordinal_words = [_][]const u8{ "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth" };
pub fn isOrdinalWord(w: []const u8) bool {
    return util.inList(&ordinal_words, w);
}
pub fn isNumericOrdinalToken(w: []const u8) bool {
    if (w.len <= 2 or !endsWithOrdSuffix(w)) return false;
    for (w[0 .. w.len - 2]) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
}
pub fn isSuperlativeWord(w: []const u8) bool {
    if (w.len >= 6 and util.eqlCi(w[w.len - 3 ..], "est")) return true;
    return util.inList(&[_][]const u8{ "best", "worst", "most", "least" }, w);
}
pub fn isNumberWord(w: []const u8) bool {
    return util.inList(&[_][]const u8{ "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "hundred", "thousand", "million", "billion" }, w);
}
pub fn nearWord(a: []const u8, b: []const u8) bool {
    if (a.len < 4 or b.len < 4) return false;
    if (a.len > b.len + 1 or b.len > a.len + 1) return false;
    if (a.len == b.len) {
        var diffs: usize = 0;
        var first_diff: usize = 0;
        var second_diff: usize = 0;
        for (a, b, 0..) |ca, cb, i| {
            if (util.lower(ca) != util.lower(cb)) {
                if (diffs == 0) first_diff = i;
                if (diffs == 1) second_diff = i;
                diffs += 1;
                if (diffs > 2) return false;
            }
        }
        if (diffs <= 1) return true;
        return second_diff == first_diff + 1 and util.lower(a[first_diff]) == util.lower(b[second_diff]) and util.lower(a[second_diff]) == util.lower(b[first_diff]);
    }
    const short = if (a.len < b.len) a else b;
    const long = if (a.len < b.len) b else a;
    var si: usize = 0;
    var li: usize = 0;
    var skipped = false;
    while (si < short.len and li < long.len) {
        if (util.lower(short[si]) == util.lower(long[li])) {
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
pub fn fuzzyTermHit(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return null;
    var i: usize = 0;
    while (util.nextTok(hay, &i)) |tk| {
        const s = tk.start;
        const tok = tk.tok;
        if (util.lower(tok[0]) == util.lower(needle[0]) and nearWord(tok, needle)) return s;
        if (needle.len >= 7) {
            if (tok.len == needle.len and util.eqlCi(tok[1..], needle[1..])) return s;
            if (tok.len == needle.len + 1 and tok.len > 2 and util.lower(tok[1]) == 'h' and util.eqlCi(tok[2..], needle[1..])) return s;
            if (needle.len == tok.len + 1 and needle.len > 2 and util.lower(needle[1]) == 'h' and util.eqlCi(tok[1..], needle[2..])) return s;
        }
    }
    return null;
}
pub fn tokenIsOtherTerm(text: []const u8, pos: usize, terms: []const []const u8, ti: usize) bool {
    var end = pos;
    while (end < text.len and util.isAlnum(text[end])) end += 1;
    const tok = text[pos..end];
    for (terms, 0..) |t2, tj| {
        if (tj != ti and util.eqlCi(tok, t2)) return true;
    }
    return false;
}
pub fn superlativeTermHit(hay: []const u8) ?usize {
    var i: usize = 0;
    while (util.nextTok(hay, &i)) |tk| {
        if (isSuperlativeWord(tk.tok)) return tk.start;
    }
    return null;
}
pub fn queryNeedsDigit(query: []const u8) bool {
    if (util.containsAnyCi(query, &.{ "how much", "how tall", "how high", "how many", "how old", "how far", "how long", "how heavy", "how fast", "how big", "price", "cost", "what year", "release date", "population" })) return true;
    if (util.containsCi(query, "convert")) {
        for (query) |ch| {
            if (ch >= '0' and ch <= '9') return true;
        }
    }
    const t = util.trim(query);
    var wi: usize = 0;
    while (wi < t.len and t[wi] != ' ' and t[wi] != '\t') wi += 1;
    if (util.eqlCi(t[0..wi], "when")) return true;
    return false;
}
pub fn isAbbrevDot(text: []const u8, dot: usize) bool {
    var s = dot;
    while (s > 0 and util.isAlnum(text[s - 1])) s -= 1;
    const w = text[s..dot];
    if (w.len == 0 or w.len == 1) return w.len == 1 and (s == 0 or text[s - 1] == '.');
    return util.inList(&.{ "rs", "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc", "approx", "dept", "fig", "al", "st", "ave" }, w);
}
pub fn yearExtreme(text: []const u8, want_max: bool) u32 {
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
pub fn maxYearIn(text: []const u8) u32 {
    return yearExtreme(text, true);
}
pub fn minYearIn(text: []const u8) u32 {
    return yearExtreme(text, false);
}
pub fn isOrdinalSuffix(s: []const u8) bool {
    if (s.len != 2) return false;
    const a = util.lower(s[0]);
    const b = util.lower(s[1]);
    return (a == 's' and b == 't') or (a == 'n' and b == 'd') or (a == 'r' and b == 'd') or (a == 't' and b == 'h');
}
pub fn endsWithOrdSuffix(t: []const u8) bool {
    if (t.len < 3) return false;
    return isOrdinalSuffix(t[t.len - 2 ..]);
}
pub fn bestSentences(text_in: []const u8, terms: []const []const u8, doc_bonus: f32, min_hits_req: usize, is_snip: bool, why_how: bool, need_digit: bool, recent_year: u32, current_val: bool, date_ask: bool, max_ver: [3]u32) ?Sent {
    var text = text_in;
    if (std.mem.indexOfScalar(u8, text, '[') != null) {
        var cleaned: List(u8) = .empty;
        var ci: usize = 0;
        while (ci < text.len) {
            if (text[ci] == '[' and ci + 1 < text.len and ci > 0 and text[ci - 1] == '.') {
                var cj = ci + 1;
                var ok = true;
                while (cj < text.len and cj - ci <= 14 and text[cj] != ']') : (cj += 1) {
                    const ch = text[cj];
                    if (!util.isAlnum(ch) and ch != ' ' and ch != ',' and ch != '.') ok = false;
                }
                if (ok and cj < text.len and text[cj] == ']' and cj > ci + 1) {
                    ci = cj + 1;
                    continue;
                }
            }
            cleaned.append(util.g_alloc, text[ci]) catch break;
            ci += 1;
        }
        if (cleaned.items.len > 0) text = cleaned.items;
    }
    if (is_snip) {
        const t = util.trim(text);
        if (t.len > 0 and t[t.len - 1] != '.' and t[t.len - 1] != '!' and t[t.len - 1] != '?') {
            text = std.mem.concat(util.g_alloc, u8, &.{ t, "." }) catch text_in;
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
                    if (!merge) {
                        const ftrim = util.trim(frag);
                        if (ftrim.len > 0 and ftrim[0] == '/') {
                            var ni = i + 1;
                            while (ni < text.len and (text[ni] == ' ' or text[ni] == '\t')) ni += 1;
                            if (ni < text.len and text[ni] == '/') merge = true;
                        }
                    }
                }
            }
            if (!merge) start = i + 1;
            i += 1;
            continue;
        }
        if ((c == '.' or c == '!' or c == '?') and (i + 1 >= text.len or text[i + 1] == ' ' or text[i + 1] == '\n') and !(c == '.' and isAbbrevDot(text, i))) {
            var cand = util.trim(text[start .. i + 1]);
            var disp = cand;
            if (std.mem.lastIndexOfScalar(u8, cand, '\n')) |nl| {
                const tail = util.trim(cand[nl + 1 ..]);
                if (tail.len >= 35 and tail.len > 0 and ((tail[0] >= 'A' and tail[0] <= 'Z') or (tail[0] >= '0' and tail[0] <= '9') or tail[0] == '"')) disp = tail;
            }
            var tail_weak = false;
            if (disp.len < cand.len) {
                var tail_hits: usize = 0;
                for (terms) |t| {
                    if (util.containsCi(disp, t) or (t.len >= 6 and util.containsCi(disp, t[0..6]))) tail_hits += 1;
                }
                if (tail_hits == 0) {
                    disp = cand;
                } else if (tail_hits < 2 and terms.len >= 2) {
                    tail_weak = true;
                } else if (terms.len >= 2) {
                    const lt = terms[terms.len - 1];
                    if (lastTermMissing(disp, lt)) tail_weak = true;
                }
            }
            if (std.mem.indexOf(u8, disp, "//") != null) {
                var cleaned: List(u8) = .empty;
                var lit = std.mem.splitScalar(u8, disp, '\n');
                var first_line = true;
                while (lit.next()) |line| {
                    if (!first_line) cleaned.append(util.g_alloc, '\n') catch {};
                    first_line = false;
                    var l = util.trim(line);
                    if (std.mem.startsWith(u8, l, "//")) {
                        l = util.trim(l[2..]);
                        if (l.len > 0 and (l[0] == '/' or l[0] == '!')) l = util.trim(l[1..]);
                    }
                    cleaned.appendSlice(util.g_alloc, l) catch {};
                }
                disp = cleaned.items;
                cand = cleaned.items;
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
                var chain_counted: usize = 0;
                for (terms, 0..) |t, ti| {
                    var hp = termHit(cand, t);
                    if (hp == null and t.len >= 3) {
                        for ([_]usize{ t.len, @min(6, t.len), if (t.len > 5) @as(usize, 5) else t.len, if (t.len > 6) @as(usize, 5) else t.len }) |plen| {
                            if (hp != null) break;
                            if (plen == 0) continue;
                            var pos2: usize = 0;
                            while (util.indexOfCi(cand, t[0..plen], pos2)) |p| {
                                if (p > 0 and util.isAlnum(cand[p - 1])) {
                                    pos2 = p + 1;
                                    continue;
                                }
                                var wend = p + plen;
                                while (wend < cand.len and util.isAlnum(cand[wend])) wend += 1;
                                const suffix = cand[p + plen .. wend];
                                var ok = util.inList(&.{ "", "s", "es", "d", "ed", "ing", "ion", "ions", "ate", "ated", "ates", "ating", "er", "ers", "est", "ly", "ness", "ment", "ments", "ity", "y", "ies", "or", "ors", "ve" }, suffix);
                                if (ok and tokenIsOtherTerm(cand, p, terms, ti)) ok = false;
                                if (ok) {
                                    hp = p;
                                    break;
                                }
                                pos2 = p + 1;
                            }
                        }
                    }
                    if (hp == null and util.eqlCi(t, "old")) {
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
                                if (t.len > suf.len + 4 and util.eqlCi(t[t.len - suf.len ..], suf)) {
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
                        var wend2 = p;
                        while (wend2 < cand.len and util.isAlnum(cand[wend2])) wend2 += 1;
                        const in_chain = (p > 0 and cand[p - 1] == '.') or (wend2 < cand.len and cand[wend2] == '.');
                        if (in_chain) {
                            if (chain_counted == 0) {
                                chain_counted = 1;
                            } else if (p < 40 and chain_counted < 2) {
                                chain_counted = 2;
                            } else {
                                hp = null;
                            }
                        }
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
                if (hits == 0) {
                    sidx += 1;
                    i += 1;
                    while (i < text.len and (text[i] == ' ' or text[i] == '\n')) i += 1;
                    start = i;
                    continue;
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
                if (util.containsAnyCi(disp, &.{ "view source", "jump to content", "printable version", "page information", "what links here", "related changes", "min read", "add us on", "subscribe", "cookie", "retrieved from", "↑", "click above", "click here", "watch this video", "wikimedia commons has media", "has media related to", "this page's", "this page’s", "step-by-step guide", "complete guide", "ultimate guide", "comprehensive guide", "in-depth guide", "easy ways to", "simple ways to", "plenty of easy ways", "many ways to", "several ways to", "common misconception", "misconception that", "common explanations include", "popular misconception", "it is a myth that", "historiography of", "modern historical debate", "historical debate around", "debate around the causes", "subject of controversy", "subject of debate", "prefer to speak of", "prefer to call", "often prefer to", "choose to call it", "this article", "this tutorial", "this guide", "my guide", "my tutorial", "this post explains", "go through this", "is a list of", "while researching ", "you may realize", "you may notice", "you may wonder", "this article will", "this guide will", "everything you need to know", "the good news is", "don't miss", "do not miss", "never miss", "provides an important update", "provides a useful summary", "this collection of original", "learning how to", "we will explore", "we'll explore", "we’ll explore", "you now know", "this is my understanding", "isn't just about", "isn’t just about", "is not just about", "is a very important part of", "ask question asked", "is a common task in", "the aim of this study", "aimed to summarize", "aimed to assess", "aimed to evaluate", "aim of this review", "we aimed to", "systematically review the current evidence", "learn more about", "we reviewed ", "we examined ", "we investigated ", "for instructions, refer", "today's article", "today’s article", "here's our ", "here is our ", "here’s our ", "here is our " })) boilerplate = true;
                if (!boilerplate) {
                    var ai2: usize = 0;
                    if (util.nextTok(disp, &ai2)) |ftk| {
                        if (util.inList(&.{ "it", "this", "these", "those", "they", "he", "she" }, ftk.tok)) {
                            const head = disp[0..@min(disp.len, 40)];
                            var head_has_term = false;
                            for (terms) |t| {
                                if (termHit(head, t) != null or fuzzyTermHit(head, t) != null) head_has_term = true;
                            }
                            if (!head_has_term) boilerplate = true;
                        }
                    }
                    if (util.containsAnyCi(disp, &.{ "this practice", "this procedure", "this process", "this method", "this approach", "this technique", "this thing" })) {
                        var generic_in_terms = false;
                        for (terms) |t| {
                            if (util.inList(&.{ "practice", "procedure", "process", "method", "approach", "technique", "thing" }, t)) generic_in_terms = true;
                        }
                        if (!generic_in_terms) boilerplate = true;
                    }
                    var gi: usize = 1;
                    while (gi + 1 < disp.len) : (gi += 1) {
                        if (disp[gi] == '.' and disp[gi + 1] >= 'A' and disp[gi + 1] <= 'Z' and disp[gi - 1] >= 'a' and disp[gi - 1] <= 'z') boilerplate = true;
                    }
                    var d0: usize = 0;
                    while (d0 < disp.len and d0 < 2 and disp[d0] >= '0' and disp[d0] <= '9') d0 += 1;
                    if (d0 >= 1 and d0 + 1 < disp.len and disp[d0] == ',' and disp[d0 + 1] == ' ') {
                        var nd: usize = 0;
                        while (d0 + 2 + nd < disp.len and disp[d0 + 2 + nd] >= '0' and disp[d0 + 2 + nd] <= '9') nd += 1;
                        if (nd == 4) boilerplate = true;
                    }
                    var has_nonascii_term = false;
                    var script_ok = false;
                    for (terms) |t| {
                        for (t) |ch| {
                            if (ch >= 0x80) has_nonascii_term = true;
                        }
                        if (has_nonascii_term and (termHit(disp, t) != null or fuzzyTermHit(disp, t) != null)) script_ok = true;
                    }
                    if (has_nonascii_term and !script_ok) boilerplate = true;
                }
                if (!boilerplate) {
                    var want_digit = false;
                    for (terms) |t| {
                        if (t.len <= 2 and util.allDigits(t)) want_digit = true;
                    }
                    if (want_digit) {
                        var pos: usize = 0;
                        while (util.indexOfCi(cand, "type ", pos)) |m| {
                            const j = m + 5;
                            var dig: usize = 0;
                            while (j + dig < cand.len and cand[j + dig] >= '0' and cand[j + dig] <= '9') dig += 1;
                            if (dig >= 1 and dig <= 2) {
                                const other = cand[j .. j + dig];
                                var known = false;
                                for (terms) |t| {
                                    if (util.eqlCi(t, other)) known = true;
                                }
                                if (!known) boilerplate = true;
                            }
                            pos = m + 5;
                        }
                        if (util.containsCi(cand, "t1d") and !util.inList(terms, "1")) boilerplate = true;
                        if (util.containsCi(cand, "t2d") and !util.inList(terms, "2")) boilerplate = true;
                    }
                }
                if (!boilerplate and why_how) {
                    if (util.indexOfCi(cand, " because ", 0)) |bp2| {
                        const pre = cand[0..bp2];
                        if (util.containsCi(pre, "n't") or util.containsCi(pre, "n’t") or util.containsCi(pre, " not ") or util.containsCi(pre, " never ")) boilerplate = true;
                    }
                }
                if (!boilerplate) {
                    var qcolor: []const u8 = "";
                    for (terms) |t| {
                        if (util.inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, t)) qcolor = t;
                    }
                    if (qcolor.len > 0) {
                        var seen: usize = 0;
                        var ci3: usize = 0;
                        while (seen < 8) {
                            const tk = util.nextTok(cand, &ci3) orelse break;
                            seen += 1;
                            if (util.inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, tk.tok) and !util.eqlCi(tk.tok, qcolor)) boilerplate = true;
                        }
                    }
                }
                if (!boilerplate and util.containsCi(cand, "(19") or (!boilerplate and util.containsCi(cand, "(20"))) {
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
                if (!boilerplate and (util.containsCi(disp, "derivation of the word") or util.containsCi(disp, "etymology of the word") or util.containsCi(disp, "etymology of the name"))) {
                    const etym_asked = util.anyInList(terms, &.{ "etymology", "derivation", "etymological" });
                    if (!etym_asked) boilerplate = true;
                }
                if (!boilerplate) {
                    var origin_ask = false;
                    for (terms) |t| {
                        if (util.startsWithCi(t, "origin")) origin_ask = true;
                    }
                    if (origin_ask) {
                        if (util.containsAnyCi(disp, &.{ "matter of dispute", "matter of debate", "exact origin", "origin is disputed", "origin is unknown", "origin remains", "remains disputed" })) boilerplate = true;
                    }
                }
                if (!boilerplate and terms.len >= 2) {
                    for ([_][]const u8{ "flight back", "way back", "way home", "return flight", "trip back", "journey back", "heading back", "on the way back" }) |rp| {
                        if (!util.containsCi(disp, rp)) continue;
                        const pa = termHit(disp, terms[terms.len - 2]);
                        const pb = termHit(disp, terms[terms.len - 1]);
                        if (!(pa != null and pb != null and pa.? < pb.?)) boilerplate = true;
                    }
                }
                const cand_digit_early = util.anyDigit(cand);
                if (util.containsAny(cand, &.{ "//", "->", "{", "}", "\\" })) boilerplate = true;
                for ([_][]const u8{ " the.", " a.", " an.", " to.", " and.", " or.", " of.", " is.", " are.", " with.", " for." }) |suf| {
                    if (disp.len > suf.len and util.eqlCi(disp[disp.len - suf.len ..], suf)) boilerplate = true;
                }
                if (!cand_digit_early and std.mem.indexOf(u8, cand, " = ") != null) boilerplate = true;
                if (!boilerplate and need_digit and util.containsCi(disp, "need to know")) boilerplate = true;
                {
                    var toks: usize = 0;
                    var caps: usize = 0;
                    var has_aux = false;
                    var ti2: usize = 0;
                    while (util.nextTok(cand, &ti2)) |tk| {
                        if (util.inList(&.{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would", "stands", "means" }, tk.tok)) has_aux = true;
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
                            const tail = util.trim(disp[op + 4 ..]);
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
                    while (util.nextTok(disp, &ti6)) |tk| {
                        const tok = tk.tok;
                        if (tok.len < 3) continue;
                        if (first_tok.len == 0) first_tok = tok;
                        ttoks += 1;
                        for (terms) |t| {
                            var m = util.eqlCi(tok, t) or nearWord(tok, t);
                            if (!m and tok.len >= 5 and t.len >= 5 and util.startsWithCi(tok, t[0..5])) m = true;
                            if (m) {
                                tmatched += 1;
                                break;
                            }
                        }
                    }
                    if (ttoks >= 6 and tmatched * 100 >= ttoks * 50 and terms.len > 0 and first_tok.len > 0) {
                        const t0 = terms[0];
                        if (util.eqlCi(first_tok, t0) or nearWord(first_tok, t0) or (first_tok.len >= 5 and t0.len >= 5 and util.startsWithCi(first_tok, t0[0..5]))) restate = true;
                    }
                }
                if (!boilerplate and disp.len > 3 and disp[0] >= '0' and disp[0] <= '9') {
                    var ni3: usize = 0;
                    while (ni3 < disp.len and ni3 < 4 and disp[ni3] >= '0' and disp[ni3] <= '9') ni3 += 1;
                    if (ni3 < disp.len and disp[ni3] == '.') {
                        var ai = ni3 + 1;
                        while (ai < disp.len and (disp[ai] == ' ' or disp[ai] >= 0x80)) ai += 1;
                        if (ai < disp.len and disp[ai] >= 'A' and disp[ai] <= 'Z' and maxYearIn(disp[0..@min(disp.len, 70)]) > 0 and util.containsCi(disp[0..@min(disp.len, 70)], " - ")) boilerplate = true;
                    }
                }
                if (util.startsWithAnyCi(disp, &.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial", "In this guide", "This guide ", "In this post", "This post ", "We compare ", "We look at ", "We have written ", "We explain ", "Here are ", "Here is ", "Here, ", "Shows ", "Read a ", "Read the ", "Read ", "Compare ", "Explore ", "Discover ", "Dive into ", "Introduction Overview ", "Check the ", "Learn how ", "Learn to ", "Learn the ", "Learn who ", "Learn what ", "Learn why ", "Learn when ", "Learn about ", "Let's ", "Let’s ", "Let us ", "Below is ", "Below are ", "The following is ", "The following are ", "The following table ", "The following chart ", "The following list ", "Also check out ", "Check out ", "Contents ", "Test your ", "Take the Quiz", "Complete ", "The complete ", "Your complete ", "See the ", "See how ", "See why ", "See when ", "We will explore ", "We'll explore ", "We’ll explore ", "Find the ", "Find a ", "Find your ", "Learn more ", "Order from ", "Order your ", "Order now", "Book your ", "Shop now", "Download now", "Get the app" })) boilerplate = true;
                if (!boilerplate) {
                    if (std.mem.indexOf(u8, disp, ": ")) |colon| {
                        if (colon <= 45) {
                            const hasAux = struct {
                                fn f(seg: []const u8) bool {
                                    var si: usize = 0;
                                    while (util.nextTok(seg, &si)) |tk| {
                                        if (util.inList(&.{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would", "stands", "means" }, tk.tok)) return true;
                                    }
                                    return false;
                                }
                            }.f;
                            const after = util.trim(disp[colon + 2 ..]);
                            var after_commas: usize = 0;
                            for (after) |ch| {
                                if (ch == ',') after_commas += 1;
                            }
                            const title_lead = util.startsWithCi(after, "a ") or util.startsWithCi(after, "an ") or util.startsWithCi(after, "the ") or util.startsWithCi(after, "this ") or util.startsWithCi(after, "its ") or util.containsCi(disp[0..colon], " vs ") or util.containsCi(disp[0..colon], " versus ") or after_commas >= 2;
                            if (!hasAux(disp[0..colon]) and !hasAux(after) and title_lead) boilerplate = true;
                        }
                    }
                }
                {
                    var di2: usize = 0;
                    if (util.nextTok(disp, &di2)) |ftk| {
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
                const pat_found = util.containsAnyCi(cand, &.{ " is a ", " is an ", " is the ", " been the ", " are a ", " are an ", " are the ", " were a ", " were the ", " been a ", " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for", " was built", " was founded", " was opened", " was completed", " was constructed", " was released", " was born", " was published", " was established", " was created", " was formed", "built the", "built in", "built from", "founded in", "opened in", "completed in", "released in", "published in", "born in" });
                var strong_pat_found = false;
                if (util.containsAnyCi(cand, &.{ " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for" })) strong_pat_found = true;
                var causal_found = false;
                if (util.containsAnyCi(cand, &.{ " occurs when", " because ", " due to ", " caused by", " install", " missing", " leads to", " as a result of", " results in" })) causal_found = true;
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
                            if (t.len > 2 and util.allDigits(t[0 .. t.len - 2]) and endsWithOrdSuffix(t)) query_has_ordinal = true;
                        }
                        if (!query_has_ordinal) {
                            {
                                var fi: usize = 0;
                                const ftok = util.nextTok(disp, &fi);
                                const has_version_term = util.anyInList(terms, &.{"version"});
                                if (!has_version_term and ftok != null and isSuperlativeWord(ftok.?.tok) and !pat_found and !util.containsCi(disp, " is ") and !util.containsCi(disp, " are ") and !util.containsCi(disp, " was ") and !util.containsCi(disp, " were ")) sup_neg = true;
                            }
                            var oi: usize = 0;
                            var prev_ordinal = false;
                            while (util.nextTok(cand, &oi)) |tk| {
                                const w = tk.tok;
                                if (prev_ordinal and isSuperlativeWord(w)) sup_neg = true;
                                prev_ordinal = isOrdinalWord(w) or isNumericOrdinalToken(w);
                            }
                            const query_has_base = util.anyInList(terms, &.{ "base", "measured" });
                            if (!query_has_base) {
                                if (util.containsAnyCi(cand, &.{ "base to peak", "from base", "ocean floor", "sea floor", "seafloor", "submarine base", "measured from", "measured this way", "when measured" })) sup_neg = true;
                            }
                            for ([_][2][]const u8{ .{ "in the sea", "sea" }, .{ "in the ocean", "ocean" }, .{ "on land", "land" }, .{ "in the air", "air" } }) |qp| {
                                const q_has = util.inList(terms, qp[1]);
                                if (!q_has and util.containsCi(cand, qp[0])) sup_neg = true;
                            }
                            if (recent_year > 0 and (util.containsCi(cand, "was the") or util.containsCi(cand, "was once the") or util.containsCi(cand, "were the"))) {
                                if (util.indexOfCi(cand, "until ", 0)) |up| {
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
                const want_fav = util.anyInList(terms, &.{ "favourites", "favorites", "favourite", "favorite" });
                var want_won_year = false;
                if (util.anyInList(terms, &.{ "won", "win", "wins" })) {
                    for (terms) |t| {
                        if (t.len == 4 and util.allDigits(t) and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) want_won_year = true;
                    }
                }
                var reach_neg = false;
                var won_ok = false;
                {
                    const has_won = util.anyInList(terms, &.{ "won", "win", "wins" });
                    if (has_won and util.containsCi(cand, "to reach") and util.containsCi(cand, "final")) reach_neg = true;
                    const has_recent = util.anyInList(terms, &.{ "recent", "latest", "current", "last" });
                    if (has_won and has_recent and (util.containsCi(cand, "had won") or util.containsCi(cand, "once before") or util.containsCi(cand, "previous"))) reach_neg = true;
                    if (has_won and has_recent and recent_year > 0) {
                        const cy = maxYearIn(cand);
                        if (cy == 0 or cy < recent_year) reach_neg = true;
                    }
                    if (has_won) {
                        var has_win_token = false;
                        if (util.containsAnyCi(cand, &.{ " won ", " won.", " win ", " win.", " wins ", "'s win", " beat ", " beaten ", " defeated ", " defeating", " beating", "winning", "victory", "winner", " crowned ", " awarded", " went to ", " prevailed", " triumphed", " claimed " })) has_win_token = true;
                        if (!has_win_token) {
                            reach_neg = true;
                        } else {
                            var year_ok = true;
                            for (terms) |t| {
                                if (t.len == 4 and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) {
                                    const all_digit = util.allDigits(t);
                                    if (!all_digit) continue;
                                    var ci4: usize = 0;
                                    while (ci4 + 4 <= cand.len) {
                                        const ch = cand[ci4];
                                        if (ch >= '0' and ch <= '9') {
                                            var j4 = ci4;
                                            while (j4 < cand.len and cand[j4] >= '0' and cand[j4] <= '9') j4 += 1;
                                            if (j4 - ci4 == 4 and (std.mem.startsWith(u8, cand[ci4..j4], "19") or std.mem.startsWith(u8, cand[ci4..j4], "20")) and !util.eqlCi(cand[ci4..j4], t)) {
                                                const historical = ci4 >= 6 and util.eqlCi(cand[ci4 - 6 .. ci4], "since ");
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
                    if (!want_fav and util.containsAnyCi(cand, &.{ "favourites to win", "favorites to win", "expected to win", "hoping to win", "aims to win", "aim to win" })) reach_neg = true;
                    if (has_won) {
                        for (terms) |t| {
                            if (t.len == 4 and util.allDigits(t) and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) {
                                if (util.containsCi(cand, "previously")) reach_neg = true;
                                if (!util.containsCi(cand, t) and !util.containsAnyCi(cand, &.{ "final", "title", "champion" }) and !util.containsCi(cand, " won ") and !util.containsCi(cand, " won.")) reach_neg = true;
                            }
                        }
                    }
                }
                var invented_neg = false;
                {
                    const want_invented = util.anyInList(terms, &.{ "invented", "invent", "invention", "inventor" });
                    if (want_invented and (util.containsCi(cand, "improved ") or util.containsCi(cand, "improvement"))) invented_neg = true;
                }
                var fav_ok = true;
                if (want_fav and !util.containsAnyCi(cand, &.{ "favourit", "favorit" })) fav_ok = false;
                var stale_neg = false;
                if (current_val) {
                    const cy_hi = maxYearIn(cand);
                    const cy_lo = minYearIn(cand);
                    if (cy_hi > 0 and recent_year > cy_hi + 2) stale_neg = true;
                    if (cy_lo > 0 and cy_hi > cy_lo + 10) stale_neg = true;
                }
                var diff_ok = true;
                {
                    const is_diff = util.anyInList(terms, &.{ "difference", "differences", "compare", "comparison", "differ" });
                    if (is_diff) {
                        diff_ok = false;
                        if (util.containsAnyCi(cand, &.{ "whereas", "while", "unlike", "however", "contrast", "on the other hand" })) diff_ok = true;
                        var di3: usize = 0;
                        while (util.nextTok(cand, &di3)) |tk| {
                            const dw = tk.tok;
                            if (util.inList(&.{ "differ", "differs", "differed", "different", "differing", "differently" }, dw)) diff_ok = true;
                        }
                        if (hits >= 2 and pat_found) diff_ok = true;
                        if (hits >= 2 and (util.containsCi(cand, "n't") or util.containsCi(cand, "n’t") or util.containsCi(cand, " does not ") or util.containsCi(cand, " is not ") or util.containsCi(cand, " are not "))) diff_ok = true;
                    }
                }
                const cand_has_digit = util.anyDigit(cand);
                var digit_ok = false;
                var year_tok = false;
                {
                    var ti4: usize = 0;
                    while (util.nextTok(cand, &ti4)) |tk| {
                        const ts4 = tk.start;
                        const tok = tk.tok;
                        const tok_digit = util.anyDigit(tok);
                        if (tok.len == 4) {
                            const all_d = util.allDigits(tok);
                            if (all_d) year_tok = true;
                        }
                        if (!tok_digit and !isNumberWord(tok)) continue;
                        if (tok.len == 4 and (std.mem.startsWith(u8, tok, "19") or std.mem.startsWith(u8, tok, "20"))) {
                            const all_digit = util.allDigits(tok);
                            if (all_digit) continue;
                        }
                        const is_term = util.inList(terms, tok);
                        if (!is_term and (!tok_digit or tok.len == 1)) {
                            const tokMatches = struct {
                                fn f(w: []const u8, t: []const u8) bool {
                                    if (util.eqlCi(w, t)) return true;
                                    if (w.len == t.len + 1 and util.eqlCi(w[0..t.len], t) and (w[t.len] == 's' or w[t.len] == 'S')) return true;
                                    if (t.len == w.len + 1 and util.eqlCi(t[0..w.len], w) and (t[w.len] == 's' or t[w.len] == 'S')) return true;
                                    const m = @min(w.len, t.len);
                                    var p: usize = 0;
                                    while (p < m and util.lower(w[p]) == util.lower(t[p])) p += 1;
                                    if (p >= 4 and p + 2 >= m) return true;
                                    return false;
                                }
                            }.f;
                            var pe = ts4;
                            while (pe > 0 and !util.isAlnum(cand[pe - 1])) pe -= 1;
                            var ps = pe;
                            while (ps > 0 and util.isAlnum(cand[ps - 1])) ps -= 1;
                            var ns = ti4;
                            while (ns < cand.len and !util.isAlnum(cand[ns])) ns += 1;
                            var ne = ns;
                            while (ne < cand.len and util.isAlnum(cand[ne])) ne += 1;
                            var adjacent = false;
                            for (terms) |t| {
                                if (tokMatches(cand[ps..pe], t) or tokMatches(cand[ns..ne], t)) adjacent = true;
                            }
                            if (!adjacent) continue;
                        }
                        if (!is_term) digit_ok = true;
                    }
                }
                const want_date = date_ask or util.anyInList(terms, &.{ "date", "year" });
                if (want_date) {
                    digit_ok = year_tok;
                    if (util.containsAnyCi(cand, &.{ "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" })) digit_ok = true;
                }
                if (need_digit) {
                    const want_len = util.anyInList(terms, &.{ "tall", "high", "deep", "wide", "far", "big", "large", "long", "fast" });
                    const want_mass = util.inList(terms, "heavy");
                    const want_time = util.anyInList(terms, &.{ "long", "old" });
                    const want_money = util.anyInList(terms, &.{ "cost", "costs", "price", "prices" });
                    if (want_len or want_mass or want_time or want_money) {
                        var unit_ok = false;
                        var prev_has_digit = false;
                        var prev_tok: []const u8 = "";
                        var prevprev_tok: []const u8 = "";
                        var ui: usize = 0;
                        while (util.nextTok(cand, &ui)) |tk| {
                            const uw = tk.tok;
                            var uw_is_unit = false;
                            if (want_len and util.inList(&.{ "m", "metre", "metres", "meter", "meters", "ft", "foot", "feet", "yard", "yards", "inch", "inches", "cm", "mm", "km", "mile", "miles", "mph", "kph" }, uw)) uw_is_unit = true;
                            if (want_mass and util.inList(&.{ "kg", "kilogram", "kilograms", "g", "gram", "grams", "mg", "lb", "lbs", "pound", "pounds", "ton", "tons", "tonne", "tonnes", "ounce", "ounces", "oz" }, uw)) uw_is_unit = true;
                            if (want_time and util.inList(&.{ "year", "years", "month", "months", "day", "days", "hour", "hours", "minute", "minutes", "second", "seconds", "week", "weeks" }, uw)) uw_is_unit = true;
                            if (want_time and util.inList(terms, "old") and !util.inList(&.{ "year", "years" }, uw)) uw_is_unit = false;
                            if (want_money and util.inList(&.{ "usd", "dollars", "dollar", "euros", "euro", "pounds", "pound", "gbp", "eur", "cents", "cent" }, uw)) uw_is_unit = true;
                            if (uw_is_unit and prev_has_digit and !util.eqlCi(prevprev_tok, "age") and !util.eqlCi(prevprev_tok, "ages") and !util.eqlCi(prevprev_tok, "aged")) unit_ok = true;
                            prev_has_digit = isNumberWord(uw) or util.anyDigit(uw);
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
                                    if (!(mj + 2 < cand.len and util.eqlCi(cand[mj..][0..3], "off") and (mj + 3 >= cand.len or !util.isAlnum(cand[mj + 3])))) all_off = false;
                                    mi2 = mj;
                                } else mi2 += 1;
                            }
                            if (any_amt and all_off) unit_ok = false;
                        }
                        if (unit_ok) digit_ok = true else digit_ok = false;
                        if (unit_ok and want_time) {
                            const wants_last = util.anyInList(terms, &.{ "last", "duration", "lasts" });
                            if (wants_last) {
                                var dur_ctx = false;
                                if (util.containsAnyCi(cand, &.{ "last", "duration", "wane", "efficacy", "effectiveness", "protection", "immune", "antibod", "persist", "decline", "fade", "expir" })) dur_ctx = true;
                                if (!dur_ctx) digit_ok = false;
                                if (util.containsCi(cand, "long covid") or util.containsCi(cand, "long-covid")) digit_ok = false;
                            }
                        }
                    }
                }
                if (need_digit) {
                    for (terms, 0..) |t, ti| {
                        if (t.len < 3) continue;
                        const all_d = util.allDigits(t);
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
                        const all_digit = util.allDigits(lt2);
                        if (all_digit) last_term_ok = true;
                    }
                }
                var version_ok = true;
                {
                    const want_version = util.inList(terms, "version");
                    const want_number = util.anyInList(terms, &.{ "latest", "stable", "current", "newest", "recent" });
                    if (want_version) {
                        var dotted = false;
                        var vi: usize = 0;
                        while (vi + 2 < cand.len) : (vi += 1) {
                            if (cand[vi] >= '0' and cand[vi] <= '9' and cand[vi + 1] == '.' and cand[vi + 2] >= '0' and cand[vi + 2] <= '9') dotted = true;
                        }
                        if (!dotted and (want_number or !util.containsCi(cand, "version"))) version_ok = false;
                        if (want_number and dotted and (max_ver[0] != 0 or max_ver[1] != 0)) {
                            const cv = util.versionParts(cand);
                            const older = cv[0] == max_ver[0] and util.verOrd(cv, max_ver) == .lt;
                            if (older) {
                                version_ok = false;
                            } else {
                                last_term_ok = true;
                                proper_ok = true;
                            }
                        }
                        if (want_number) {
                            if (util.containsAnyCi(cand, &.{ "is almost here", "almost here", "expected in the coming", "coming weeks", "coming soon", "will be released", "expected to be released", "not yet released", "upcoming release" })) version_ok = false;
                        }
                    }
                }
                if (hits >= min_hits_req and (terms.len >= 5 or (terms.len >= 3 and term_hit_flags[0]))) last_term_ok = true;
                if (!last_term_ok and hits >= min_hits_req and terms.len > 0) {
                    const lt3 = terms[terms.len - 1];
                    if (util.inList(&.{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had" }, lt3)) last_term_ok = true;
                }
                if (!last_term_ok and strong_pat_found and hits >= min_hits_req and terms.len >= 2) last_term_ok = true;
                if (!last_term_ok and terms.len == 2 and hits == 1 and pat_found and term_hit_flags[0] and !term_hit_flags[1]) {
                    const lt4 = terms[1];
                    if (util.inList(&.{ "work", "works", "meaning", "mean", "means", "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }, lt4)) last_term_ok = true;
                }
                if (!last_term_ok and terms.len == 2 and hits == 1 and strong_pat_found and term_hit_flags[0] and !term_hit_flags[1]) {
                    const lt5 = terms[1];
                    if (util.inList(&.{ "originate", "originated", "originates", "origin", "origins" }, lt5)) last_term_ok = true;
                }
                if (!last_term_ok and phrase_found and pat_found and hits >= min_hits_req) last_term_ok = true;
                if (!last_term_ok and need_digit and cand_has_digit and terms.len > 0) {
                    const lt = terms[terms.len - 1];
                    if (util.inList(&.{ "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }, lt)) last_term_ok = true;
                }
                if (!last_term_ok and why_how and causal_found and hits >= 1) last_term_ok = true;
                if (!last_term_ok and hits >= min_hits_req and terms.len >= 2 and isShapeWord(terms[terms.len - 1])) last_term_ok = true;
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
                        if (!isDistinctTerm(t)) continue;
                        distinct_total += 1;
                        _ = ti;
                        if (termHit(cand, t) != null or fuzzyTermHit(cand, t) != null) distinct_hit += 1;
                    }
                    if (distinct_total >= 2 and distinct_hit == 0) distinct_ok = false;
                    if (distinct_total >= 3 and distinct_hit < 3) {
                        const la = terms[terms.len - 2];
                        const lb = terms[terms.len - 1];
                        const ha = termHit(cand, la) != null or fuzzyTermHit(cand, la) != null;
                        const hb = termHit(cand, lb) != null or fuzzyTermHit(cand, lb) != null;
                        if (!ha and !hb and isDistinctTerm(la) and isDistinctTerm(lb) and !isShapeWord(la) and !isShapeWord(lb)) distinct_ok = false;
                    }
                }
                if (hits > 0 and distinct_ok and fav_ok and (!want_won_year or won_ok) and last_term_ok and proper_ok and version_ok and diff_ok and !sup_neg and !reach_neg and !invented_neg and !stale_neg and (!need_digit or digit_ok) and (hits >= min_hits_req or (terms.len == 2 and hits == 1 and pat_found) or (terms.len == 2 and hits == 1 and causal_found) or (hits >= 1 and hits + 1 >= min_hits_req and min_hits_req <= 2 and strong_pat_found) or (why_how and causal_found and hits >= 1 and terms.len >= 2 and terms.len <= 6) or (won_ok and hits >= 2) or (last2_ok and hits + 1 >= min_hits_req)) and !boilerplate and !restate and !is_question) {
                    const has_digit = cand_has_digit;
                    if (has_digit and need_digit) {
                        score += 1.5;
                        var di8: usize = 0;
                        var tidx: usize = 0;
                        var last_d: usize = std.math.maxInt(usize);
                        var last_t: usize = std.math.maxInt(usize);
                        var digit_near_term = false;
                        while (util.nextTok(cand, &di8)) |tk| {
                            const isdig = util.anyDigit(tk.tok);
                            var isterm = false;
                            if (!isdig) {
                                for (terms) |t| {
                                    if (util.eqlCi(tk.tok, t) or nearWord(tk.tok, t)) isterm = true;
                                }
                            }
                            if (isdig) {
                                if (last_t != std.math.maxInt(usize) and tidx - last_t <= 2) digit_near_term = true;
                                last_d = tidx;
                            }
                            if (isterm) {
                                if (last_d != std.math.maxInt(usize) and tidx - last_d <= 2) digit_near_term = true;
                                last_t = tidx;
                            }
                            tidx += 1;
                        }
                        if (digit_near_term) score += 2.0;
                    }
                    if (date_ask and !year_tok) score -= 4.0;
                    {
                        const query_not = util.anyInList(terms, &.{"not"});
                        if (query_not) {
                            var cand_not = false;
                            var ni2: usize = 0;
                            while (util.nextTok(cand, &ni2)) |tk| {
                                const nw = tk.tok;
                                if (util.eqlCi(nw, "not") or util.eqlCi(nw, "no") or util.eqlCi(nw, "never")) cand_not = true;
                                if (ni2 + 1 < cand.len and cand[ni2] == '\'' and (cand[ni2 + 1] == 't' or cand[ni2 + 1] == 'T')) cand_not = true;
                            }
                            if (!cand_not) score -= 6.0;
                        }
                    }
                    if (terms.len >= 3) {
                        var tail_missing: usize = 0;
                        for (terms[terms.len - 2 ..], 0..) |t, j| {
                            const ti = terms.len - 2 + j;
                            if (t.len < 4 or isShapeWord(t)) continue;
                            if (ti < term_hit_flags.len and !term_hit_flags[ti]) tail_missing += 1;
                        }
                        const per_missing: f32 = if (cand_has_digit) 1.5 else 3.0;
                        score -= @as(f32, @floatFromInt(tail_missing)) * per_missing;
                    }
                    {
                        var has_aux2 = false;
                        var commas2: usize = 0;
                        var ti7: usize = 0;
                        while (util.nextTok(disp, &ti7)) |tk| {
                            if (util.inList(&.{ "is", "are", "was", "were", "has", "have", "had", "be", "been", "am", "can", "will", "would" }, tk.tok)) has_aux2 = true;
                        }
                        for (disp) |ch| {
                            if (ch == ',') commas2 += 1;
                        }
                        var dt = util.trim(disp);
                        if (dt.len > 0 and dt[dt.len - 1] == '.') dt = dt[0 .. dt.len - 1];
                        const tail_year = dt.len >= 4 and util.allDigits(dt[dt.len - 4 ..]) and (dt.len == 4 or dt[dt.len - 5] == ' ');
                        var temporal_open = false;
                        {
                            var vi2: usize = 0;
                            if (util.nextTok(disp, &vi2)) |tk| {
                                if (util.eqlCi(tk.tok, "today") or util.eqlCi(tk.tok, "today's") or util.eqlCi(tk.tok, "tonight") or util.eqlCi(tk.tok, "tonight's") or util.eqlCi(tk.tok, "now") or util.eqlCi(tk.tok, "currently")) temporal_open = true;
                            }
                        }
                        if (!has_aux2 and !pat_found and !causal_found and (commas2 >= 3 or tail_year or temporal_open)) score -= 4.0;
                    }
                    if (pat_found) score += 2.0;
                    if (want_date and year_tok) {
                        var ev_hit = false;
                        for ([_][]const u8{ "built", "founded", "opened", "completed", "constructed", "released", "published", "born", "established", "formed", "created" }) |ev| {
                            if (ev_hit) break;
                            var epos: usize = 0;
                            while (util.indexOfCi(cand, ev, epos)) |m| {
                                const ws = if (m > 45) m - 45 else 0;
                                const we = @min(cand.len, m + ev.len + 45);
                                var ypos: usize = we;
                                var yi = ws;
                                while (yi + 4 <= we) : (yi += 1) {
                                    if (cand[yi] >= '0' and cand[yi] <= '9' and cand[yi + 1] >= '0' and cand[yi + 1] <= '9' and cand[yi + 2] >= '0' and cand[yi + 2] <= '9' and cand[yi + 3] >= '0' and cand[yi + 3] <= '9' and (yi == 0 or !(cand[yi - 1] >= '0' and cand[yi - 1] <= '9')) and (yi + 4 >= cand.len or !(cand[yi + 4] >= '0' and cand[yi + 4] <= '9'))) {
                                        const yv = std.fmt.parseInt(u32, cand[yi .. yi + 4], 10) catch 0;
                                        if (yv >= 1000 and yv <= 2099) {
                                            ypos = yi;
                                            break;
                                        }
                                    }
                                }
                                if (ypos < we and (terms.len == 0 or termHit(cand[0..ypos], terms[0]) != null or fuzzyTermHit(cand[0..ypos], terms[0]) != null)) {
                                    ev_hit = true;
                                    break;
                                }
                                epos = m + ev.len;
                            }
                        }
                        if (ev_hit) score += 3.0;
                    }
                    if (strong_pat_found and hits == 1) score += 2.0;
                    if (won_ok and hits <= 2) score += 2.0;
                    {
                        var ti: usize = 0;
                        const first_tok = if (util.nextTok(disp, &ti)) |tk| tk.tok else "";
                        if (terms.len > 0 and (util.eqlCi(first_tok, terms[0]) or fuzzyTermHit(first_tok, terms[0]) != null)) score += 3.0;
                        if (terms.len >= 2 and (util.eqlCi(first_tok, terms[terms.len - 1]) or fuzzyTermHit(first_tok, terms[terms.len - 1]) != null)) score += 1.5;
                    }
                    if (causal_found and why_how and terms.len >= 2) {
                        const has_many_much = util.anyInList(terms, &.{ "many", "much" });
                        if (!has_many_much) score += 5.0;
                    }
                    if (util.startsWithAnyCi(disp, &.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial" })) score -= 3.0;
                    if (is_snip and std.mem.indexOfScalar(u8, text, '?') != null) score -= 3.0;
                    if (util.startsWithAnyCi(disp, &.{ "He ", "She ", "They ", "This ", "These ", "Those ", "It ", "My ", "I ", "Because " })) score -= 2.5;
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
pub fn salientTokens(sentence: []const u8, terms: []const []const u8, out: *List([]const u8)) !void {
    var i: usize = 0;
    while (util.nextTok(sentence, &i)) |tk| {
        const w = tk.tok;
        if (w.len < 2) continue;
        const has_digit = util.anyDigit(w);
        const in_terms = util.inList(terms, w);
        if (has_digit or (w.len >= 5 and !in_terms and !isStop(w))) {
            const dup = util.inList(out.items, w);
            if (!dup) try out.append(util.g_alloc, w);
        }
    }
}

pub fn sharedLongTokens(a: []const u8, b: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (util.nextTok(a, &i)) |ta| {
        const w = ta.tok;
        if (w.len < 4 or isStop(w)) continue;
        var dup = false;
        var j: usize = 0;
        while (util.nextTok(a, &j)) |tb| {
            if (tb.start >= ta.start) break;
            if (util.eqlCi(tb.tok, w)) dup = true;
        }
        if (dup) continue;
        var k: usize = 0;
        while (util.nextTok(b, &k)) |tk| {
            if (util.eqlCi(tk.tok, w)) {
                count += 1;
                break;
            }
        }
    }
    return count;
}
