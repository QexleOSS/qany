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
    if (needle.len < 4) return null;
    const n0 = util.lower(needle[0]);
    var i: usize = 0;
    while (util.nextTok(hay, &i)) |tk| {
        const s = tk.start;
        const tok = tk.tok;
        if (tok.len < 4) continue;
        if (util.lower(tok[0]) == n0 and nearWord(tok, needle)) return s;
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
const query_needs_digit_matcher = util.SubstringSet(&.{ "how much", "how tall", "how high", "how many", "how old", "how far", "how long", "how heavy", "how fast", "how big", "price", "cost", "what year", "release date", "population", "distance from", "distance between", "distance to", " in km", " in miles", " in meters", " in metres", " in feet", " in kg", " in pounds", " in celsius", " in fahrenheit", "boiling point", "melting point", "lifespan", "diameter of", "radius of", "circumference of", "altitude of", "elevation of" });

pub fn queryNeedsDigit(query: []const u8) bool {
    if (query_needs_digit_matcher.matchesCi(query)) return true;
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
    if (w.len == 0) return false;
    if (w.len == 1 and (s == 0 or text[s - 1] == '.')) return true;
    if (w.len <= 2 and util.allDigits(w)) {
        var prev = s;
        while (prev > 0 and (text[prev - 1] == ' ' or text[prev - 1] == '\t')) prev -= 1;
        if (prev == 0 or text[prev - 1] == ':' or text[prev - 1] == '\n') return true;
    }
    if (w.len == 1) return false;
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
const boilerplate_subs = util.SubstringSet(&.{ "view source", "jump to content", "printable version", "page information", "what links here", "related changes", "min read", "add us on", "subscribe", "cookie", "retrieved from", "↑", "click above", "click here", "watch this video", "wikimedia commons has media", "has media related to", "this page's", "this page’s", "step-by-step guide", "complete guide", "ultimate guide", "comprehensive guide", "in-depth guide", "easy ways to", "simple ways to", "plenty of easy ways", "many ways to", "several ways to", "common misconception", "misconception that", "common explanations include", "popular misconception", "it is a myth that", "historiography of", "modern historical debate", "historical debate around", "debate around the causes", "subject of controversy", "subject of debate", "prefer to speak of", "prefer to call", "often prefer to", "choose to call it", "this article", "this tutorial", "this guide", "my guide", "my tutorial", "this post explains", "go through this", "is a list of", "while researching ", "you may realize", "you may notice", "you may wonder", "this article will", "this guide will", "everything you need to know", "the good news is", "don't miss", "do not miss", "never miss", "provides an important update", "provides a useful summary", "this collection of original", "learning how to", "we will explore", "we'll explore", "we’ll explore", "you now know", "this is my understanding", "isn't just about", "isn’t just about", "is not just about", "is a very important part of", "ask question asked", "is a common task in", "the aim of this study", "aimed to summarize", "aimed to assess", "aimed to evaluate", "aim of this review", "we aimed to", "systematically review the current evidence", "learn more about", "we reviewed ", "we examined ", "we investigated ", "for instructions, refer", "today's article", "today’s article", "here's our ", "here is our ", "here’s our ", "as follows", "shown below", "listed below", "see the guide", "see our guide", "refer to the guide", "check out our guide", "read our guide", "detailed comparison of", "comprehensive comparison of", "comprehensive technical analysis", "in-depth look at", "deep dive into", "let us know", "comment form", "comments below", "leave a comment" });
const boilerplate_pfxs = util.PrefixSet(&.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial", "In this guide", "This guide ", "In this post", "This post ", "In this section", "In this chapter", "In previous articles", "In a previous article", "In our previous ", "In the example below", "In this example", "In the above example", "In the following example", "The example below", "The example above", "As shown below", "As shown above", "For more information", "For more details", "Description: ", "We compare ", "We look at ", "We have written ", "We explain ", "Here are ", "Here is ", "Here, ", "Shows ", "Read a ", "Read the ", "Read ", "Compare ", "Explore ", "Discover ", "Dive into ", "Introduction Overview ", "Check the ", "Learn how ", "Learn to ", "Learn the ", "Learn who ", "Learn what ", "Learn why ", "Learn when ", "Learn about ", "Let's ", "Let’s ", "Let us ", "Below is ", "Below are ", "The following is ", "The following are ", "The following table ", "The following chart ", "The following list ", "Also check out ", "Check out ", "Contents ", "Test your ", "Take the Quiz", "Complete ", "The complete ", "Your complete ", "See the ", "See how ", "See why ", "See when ", "We will explore ", "We'll explore ", "We’ll explore ", "Find the ", "Find a ", "Find your ", "Learn more ", "Order from ", "Order your ", "Order now", "Book your ", "Shop now", "Download now", "Get the app" });
const pat_subs = util.SubstringSet(&.{ " is a ", " is an ", " is the ", " been the ", " are a ", " are an ", " are the ", " were a ", " were the ", " been a ", " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for", " was built", " was founded", " was opened", " was completed", " was constructed", " was released", " was born", " was published", " was established", " was created", " was formed", "built the", "built in", "built from", "founded in", "opened in", "completed in", "released in", "published in", "born in" });
const strong_pat_subs = util.SubstringSet(&.{ " refers to", " defined as", " known as", " originated", " indigenous to ", " founded", " written by", " credited with", " stands for", " stand for" });
const causal_subs = util.SubstringSet(&.{ " occurs when", " because ", " due to ", " caused by", " install", " missing", " leads to", " as a result of", " results in" });
const win_tok_subs = util.SubstringSet(&.{ " won ", " won.", " win ", " win.", " wins ", "'s win", " beat ", " beaten ", " defeated ", " defeating", " beating", "winning", "victory", "winner", " crowned ", " awarded", " went to ", " prevailed", " triumphed", " claimed " });
const month_subs = util.SubstringSet(&.{ "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" });
const penalty_pfxs1 = util.PrefixSet(&.{ "To understand ", "To learn ", "In this article", "This article ", "In this tutorial" });
const penalty_pfxs2 = util.PrefixSet(&.{ "He ", "She ", "They ", "This ", "These ", "Those ", "It ", "If this ", "If that ", "My ", "I ", "Because ", "In contrast,", "In contrast ", "Conversely,", "However,", "Nevertheless,", "Nonetheless,", "On the other hand,", "Furthermore,", "Moreover,", "Additionally,", "Instead,", "Meanwhile,", "Once installed,", "Once configured," });
const generic_this_subs = util.SubstringSet(&.{ "this practice", "this procedure", "this process", "this method", "this approach", "this technique", "this thing" });
const origin_dispute_subs = util.SubstringSet(&.{ "matter of dispute", "matter of debate", "exact origin", "origin is disputed", "origin is unknown", "origin remains", "remains disputed" });
const base_meas_subs = util.SubstringSet(&.{ "base to peak", "from base", "ocean floor", "sea floor", "seafloor", "submarine base", "measured from", "measured this way", "when measured" });
const fav_win_subs = util.SubstringSet(&.{ "favourites to win", "favorites to win", "expected to win", "hoping to win", "aims to win", "aim to win" });
const diff_kw_subs = util.SubstringSet(&.{ "whereas", "while", "unlike", "however", "contrast", "on the other hand" });
const dur_ctx_subs = util.SubstringSet(&.{ "last", "duration", "wane", "efficacy", "effectiveness", "protection", "immune", "antibod", "persist", "decline", "fade", "expir" });
const upcoming_subs = util.SubstringSet(&.{ "is almost here", "almost here", "expected in the coming", "coming weeks", "coming soon", "will be released", "expected to be released", "not yet released", "upcoming release" });

const suffix_map = std.StaticStringMap(void).initComptime(.{
    .{ "", {} },     .{ "s", {} },     .{ "es", {} },   .{ "d", {} },     .{ "ed", {} },
    .{ "ing", {} },  .{ "ion", {} },   .{ "ions", {} }, .{ "ate", {} },   .{ "ated", {} },
    .{ "ates", {} }, .{ "ating", {} }, .{ "er", {} },   .{ "ers", {} },   .{ "est", {} },
    .{ "ly", {} },   .{ "ness", {} },  .{ "ment", {} }, .{ "ments", {} }, .{ "ity", {} },
    .{ "y", {} },    .{ "ies", {} },   .{ "or", {} },   .{ "ors", {} },   .{ "ve", {} },
});
const aux_map = std.StaticStringMap(void).initComptime(.{
    .{ "is", {} },   .{ "are", {} },  .{ "was", {} },   .{ "were", {} },   .{ "has", {} },
    .{ "have", {} }, .{ "had", {} },  .{ "be", {} },    .{ "been", {} },   .{ "am", {} },
    .{ "can", {} },  .{ "will", {} }, .{ "would", {} }, .{ "stands", {} }, .{ "means", {} },
});
const aux2_map = std.StaticStringMap(void).initComptime(.{
    .{ "is", {} },   .{ "are", {} },  .{ "was", {} },   .{ "were", {} }, .{ "has", {} },
    .{ "have", {} }, .{ "had", {} },  .{ "be", {} },    .{ "been", {} }, .{ "am", {} },
    .{ "can", {} },  .{ "will", {} }, .{ "would", {} },
});
const num_word_map = std.StaticStringMap(void).initComptime(.{
    .{ "zero", {} },    .{ "one", {} },     .{ "two", {} },       .{ "three", {} },    .{ "four", {} },
    .{ "five", {} },    .{ "six", {} },     .{ "seven", {} },     .{ "eight", {} },    .{ "nine", {} },
    .{ "ten", {} },     .{ "eleven", {} },  .{ "twelve", {} },    .{ "thirteen", {} }, .{ "fourteen", {} },
    .{ "fifteen", {} }, .{ "sixteen", {} }, .{ "seventeen", {} }, .{ "eighteen", {} }, .{ "nineteen", {} },
    .{ "twenty", {} },  .{ "hundred", {} }, .{ "thousand", {} },  .{ "million", {} },  .{ "billion", {} },
});

inline fn firstCharBit(c: u8) u64 {
    if (c >= 'a' and c <= 'z') return @as(u64, 1) << @as(u6, @intCast(c - 'a'));
    if (c >= '0' and c <= '9') return @as(u64, 1) << @as(u6, @intCast(26 + (c - '0')));
    return @as(u64, 1) << 63;
}

fn termHitLower(hay_orig: []const u8, hay_lo: []const u8, needle_lo: []const u8, start_pos: usize) ?usize {
    if (needle_lo.len == 0 or start_pos >= hay_lo.len) return null;
    var pos: usize = start_pos;
    while (std.mem.indexOfPos(u8, hay_lo, pos, needle_lo)) |m| {
        const end_ok = m + needle_lo.len >= hay_orig.len or !util.isAlnum(hay_orig[m + needle_lo.len]) or (hay_orig[m + needle_lo.len] >= 'A' and hay_orig[m + needle_lo.len] <= 'Z');
        if ((m == 0 or !util.isAlnum(hay_orig[m - 1])) and end_ok) return m;
        pos = m + 1;
    }
    return null;
}

fn nearWordLower(a: []const u8, b: []const u8) bool {
    if (a.len < 4 or b.len < 4) return false;
    if (a.len > b.len + 1 or b.len > a.len + 1) return false;
    if (a.len == b.len) {
        var diffs: usize = 0;
        var first_diff: usize = 0;
        var second_diff: usize = 0;
        for (a, b, 0..) |ca, cb, i| {
            if (ca != cb) {
                if (diffs == 0) first_diff = i;
                if (diffs == 1) second_diff = i;
                diffs += 1;
                if (diffs > 2) return false;
            }
        }
        if (diffs <= 1) return true;
        return second_diff == first_diff + 1 and a[first_diff] == b[second_diff] and a[second_diff] == b[first_diff];
    }
    const short = if (a.len < b.len) a else b;
    const long = if (a.len < b.len) b else a;
    var si: usize = 0;
    var li: usize = 0;
    var skipped = false;
    while (si < short.len and li < long.len) {
        if (short[si] == long[li]) {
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

fn fuzzyTermHitToks(cand_lo: []const u8, tok_starts: []const u16, tok_ends: []const u16, first_mask: u64, needle_lo: []const u8) ?usize {
    if (needle_lo.len < 4) return null;
    const n0 = needle_lo[0];
    if (needle_lo.len < 7 and (first_mask & firstCharBit(n0)) == 0) return null;
    for (tok_starts, tok_ends) |st16, en16| {
        const st: usize = st16;
        const tok = cand_lo[st..en16];
        if (tok.len < 4) continue;
        if (tok[0] == n0 and nearWordLower(tok, needle_lo)) return st;
        if (needle_lo.len >= 7) {
            if (tok.len == needle_lo.len and std.mem.eql(u8, tok[1..], needle_lo[1..])) return st;
            if (tok.len == needle_lo.len + 1 and tok.len > 2 and tok[1] == 'h' and std.mem.eql(u8, tok[2..], needle_lo[1..])) return st;
            if (needle_lo.len == tok.len + 1 and needle_lo.len > 2 and needle_lo[1] == 'h' and std.mem.eql(u8, tok[1..], needle_lo[2..])) return st;
        }
    }
    return null;
}

fn tokenIsOtherTermLower(cand_lo: []const u8, pos: usize, terms_lo: []const []const u8, ti: usize) bool {
    var end = pos;
    while (end < cand_lo.len and util.isAlnum(cand_lo[end])) end += 1;
    const tok = cand_lo[pos..end];
    for (terms_lo, 0..) |t2, tj| {
        if (tj != ti and std.mem.eql(u8, tok, t2)) return true;
    }
    return false;
}

pub fn bestSentences(text_in: []const u8, terms: []const []const u8, doc_bonus: f32, min_hits_req: usize, is_snip: bool, why_how: bool, need_digit: bool, recent_year: u32, current_val: bool, date_ask: bool, max_ver: [3]u32) ?Sent {
    var text = text_in;
    if (std.mem.indexOf(u8, text, ".[")) |first_dot_b| {
        var cleaned: List(u8) = .empty;
        cleaned.ensureTotalCapacity(util.g_alloc, text.len) catch {};
        var ci: usize = first_dot_b + 1;
        cleaned.appendSlice(util.g_alloc, text[0..ci]) catch {};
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
                    if (ci < text.len) {
                        const nxt = std.mem.indexOfPos(u8, text, ci, ".[") orelse {
                            cleaned.appendSlice(util.g_alloc, text[ci..]) catch break;
                            break;
                        };
                        cleaned.appendSlice(util.g_alloc, text[ci .. nxt + 1]) catch break;
                        ci = nxt + 1;
                    }
                    continue;
                }
            }
            cleaned.append(util.g_alloc, text[ci]) catch break;
            ci += 1;
            const nxt = std.mem.indexOfPos(u8, text, ci, ".[") orelse {
                cleaned.appendSlice(util.g_alloc, text[ci..]) catch break;
                break;
            };
            cleaned.appendSlice(util.g_alloc, text[ci .. nxt + 1]) catch break;
            ci = nxt + 1;
        }
        if (cleaned.items.len > 0) text = cleaned.items;
    }
    if (is_snip) {
        const t = util.trim(text);
        if (t.len > 0 and t.len < 220 and t[t.len - 1] != '.' and t[t.len - 1] != '!' and t[t.len - 1] != '?' and t[t.len - 1] != ',' and t[t.len - 1] != ':' and t[t.len - 1] != ';' and t[t.len - 1] != '-' and t[t.len - 1] != '(' and !std.mem.endsWith(u8, t, "…")) {
            const has_prior_end = std.mem.indexOf(u8, t, ". ") != null or std.mem.indexOf(u8, t, "! ") != null or std.mem.indexOf(u8, t, "? ") != null;
            if (!has_prior_end) {
                var lw_start = t.len;
                while (lw_start > 0 and util.isAlnum(t[lw_start - 1])) lw_start -= 1;
                const last_word = t[lw_start..];
                const dangling = util.inList(&.{ "a", "an", "the", "of", "in", "to", "for", "with", "on", "at", "by", "from", "as", "and", "or", "but", "is", "are", "was", "were", "be", "been", "that", "which", "who", "whose", "its", "their", "your", "our", "my", "his", "her", "this", "these", "those", "not", "no", "if", "when", "while", "where" }, last_word);
                if (!dangling) {
                    text = std.mem.concat(util.g_alloc, u8, &.{ t, "." }) catch text_in;
                }
            }
        }
    }

    const nterms = @min(terms.len, 16);
    var term_lo_storage: [16][64]u8 = undefined;
    var terms_lo_buf: [16][]const u8 = undefined;
    var term_is_superlative: [16]bool = @splat(false);
    var term_is_distinct: [16]bool = @splat(false);
    var term_is_old: [16]bool = @splat(false);
    var term_stem_buf: [16]?[]const u8 = @splat(null);
    var term_is_year: [16]bool = @splat(false);
    var term_is_all_digits: [16]bool = @splat(false);
    var term_has_nonascii: [16]bool = @splat(false);
    var term_is_alnum: [16]bool = @splat(false);
    var term_first_bit: [16]u64 = @splat(0);
    var term_last_bit: [16]u64 = @splat(0);
    var term_stem_last_bit: [16]u64 = @splat(0);
    var term_len7_mask: [16]u64 = @splat(0);
    var term_stem_len7_mask: [16]u64 = @splat(0);
    var has_nonascii_term = false;
    var generic_in_terms = false;
    var want_digit_type = false;
    var qcolor: []const u8 = "";
    var origin_ask = false;
    var has_sup = false;
    var query_has_ordinal = false;
    var want_won_year = false;
    var distinct_total: usize = 0;

    const has_won = util.anyInList(terms, &.{ "won", "win", "wins" });
    const has_recent = util.anyInList(terms, &.{ "recent", "latest", "current", "last" });
    const want_fav = util.anyInList(terms, &.{ "favourites", "favorites", "favourite", "favorite" });
    const want_invented = util.anyInList(terms, &.{ "invented", "invent", "invention", "inventor" });
    const is_diff = util.anyInList(terms, &.{ "difference", "differences", "compare", "comparison", "differ" });
    const want_date = date_ask or util.anyInList(terms, &.{ "date", "year" });
    const want_len = need_digit and util.anyInList(terms, &.{ "tall", "high", "deep", "wide", "far", "big", "large", "long", "fast", "distance", "height", "depth", "width", "diameter", "radius", "circumference", "altitude", "elevation", "km", "kilometers", "kilometres", "miles", "meters", "metres", "feet", "ft", "cm", "mm", "mph", "kph" });
    const want_mass = need_digit and util.anyInList(terms, &.{ "heavy", "weight", "mass", "kg", "pounds", "lbs", "grams" });
    const want_time = need_digit and util.anyInList(terms, &.{ "long", "old", "lifespan" });
    const want_money = need_digit and util.anyInList(terms, &.{ "cost", "costs", "price", "prices" });
    const wants_last = want_time and util.anyInList(terms, &.{ "last", "duration", "lasts" });
    const terms_has_old = want_time and util.inList(terms, "old");
    const terms_has_1 = util.inList(terms, "1");
    const terms_has_2 = util.inList(terms, "2");
    const etym_asked = util.anyInList(terms, &.{ "etymology", "derivation", "etymological" });
    const has_version_term = util.anyInList(terms, &.{"version"});
    const query_has_base = util.anyInList(terms, &.{ "base", "measured" });
    const q_has_sea = util.inList(terms, "sea");
    const q_has_ocean = util.inList(terms, "ocean");
    const q_has_land = util.inList(terms, "land");
    const q_has_air = util.inList(terms, "air");
    const want_version = util.inList(terms, "version");
    const want_number = want_version and util.anyInList(terms, &.{ "latest", "stable", "current", "newest", "recent" });
    const query_not = util.anyInList(terms, &.{"not"});
    const has_many_much = util.anyInList(terms, &.{ "many", "much" });

    for (terms[0..nterms], 0..) |t, ti| {
        const tlo = if (t.len <= 64)
            util.lowerSlice(&term_lo_storage[ti], t)
        else blk: {
            const dup = util.g_alloc.alloc(u8, t.len) catch break :blk t;
            break :blk util.lowerSlice(dup, t);
        };
        terms_lo_buf[ti] = tlo;
        term_is_superlative[ti] = isSuperlativeWord(tlo);
        if (term_is_superlative[ti]) has_sup = true;
        if (isOrdinalWord(tlo) or (tlo.len > 2 and util.allDigits(tlo[0 .. tlo.len - 2]) and endsWithOrdSuffix(tlo))) query_has_ordinal = true;
        term_is_distinct[ti] = isDistinctTerm(t);
        if (term_is_distinct[ti]) distinct_total += 1;
        term_is_old[ti] = std.mem.eql(u8, tlo, "old");
        term_is_all_digits[ti] = util.allDigits(t);
        if (t.len <= 2 and term_is_all_digits[ti]) want_digit_type = true;
        if (t.len == 4 and term_is_all_digits[ti] and (std.mem.startsWith(u8, t, "19") or std.mem.startsWith(u8, t, "20"))) {
            term_is_year[ti] = true;
            if (has_won) want_won_year = true;
        }
        if (util.inList(&.{ "practice", "procedure", "process", "method", "approach", "technique", "thing" }, tlo)) generic_in_terms = true;
        if (util.inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, tlo)) qcolor = tlo;
        if (std.mem.startsWith(u8, tlo, "origin")) origin_ask = true;
        for (t) |ch| {
            if (ch >= 0x80) {
                term_has_nonascii[ti] = true;
                has_nonascii_term = true;
                break;
            }
        }
        var all_alnum = tlo.len > 0;
        for (tlo) |ch| {
            if (!util.isAlnum(ch)) {
                all_alnum = false;
                break;
            }
        }
        term_is_alnum[ti] = all_alnum;
        if (tlo.len > 0) {
            term_first_bit[ti] = firstCharBit(tlo[0]);
            term_last_bit[ti] = firstCharBit(tlo[tlo.len - 1]);
            if (tlo.len >= 7 and tlo.len <= 62) {
                term_len7_mask[ti] = @as(u64, 7) << @as(u6, @intCast(tlo.len - 1));
            } else if (tlo.len >= 7) {
                term_len7_mask[ti] = @as(u64, 1) << 63;
            }
        }
        if (tlo.len >= 7) {
            for ([_][]const u8{ "ations", "ation", "ating", "ated", "ates", "ings", "ing", "edly", "ed", "ions", "ion", "ness", "ment", "ate", "ies", "es", "ly", "s" }) |suf| {
                if (tlo.len > suf.len + 4 and std.mem.endsWith(u8, tlo, suf)) {
                    const st_s = tlo[0 .. tlo.len - suf.len];
                    term_stem_buf[ti] = st_s;
                    term_stem_last_bit[ti] = firstCharBit(st_s[st_s.len - 1]);
                    if (st_s.len >= 7 and st_s.len <= 62) {
                        term_stem_len7_mask[ti] = @as(u64, 7) << @as(u6, @intCast(st_s.len - 1));
                    } else if (st_s.len >= 7) {
                        term_stem_len7_mask[ti] = @as(u64, 1) << 63;
                    }
                    break;
                }
            }
        }
    }
    const terms_lo = terms_lo_buf[0..nterms];
    const lt_is_year = nterms > 0 and term_is_year[nterms - 1];
    const lt_is_lt3 = nterms > 0 and util.inList(&.{ "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had" }, terms_lo[nterms - 1]);
    const lt_is_lt4 = nterms == 2 and util.inList(&.{ "work", "works", "meaning", "mean", "means", "child", "children", "kids", "kid", "example", "examples", "today", "quickly", "briefly", "happen", "happened", "occur", "occurred", "occurs", "have", "has", "had", "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost" }, terms_lo[1]);
    const lt_is_lt5 = nterms == 2 and util.inList(&.{ "originate", "originated", "originates", "origin", "origins" }, terms_lo[1]);
    const lt_is_unit = nterms > 0 and util.inList(&.{ "tall", "high", "long", "far", "old", "much", "many", "big", "heavy", "fast", "deep", "wide", "large", "price", "cost", "km", "kilometers", "kilometres", "miles", "mile", "meters", "metres", "meter", "feet", "ft", "kg", "pounds", "lbs", "celsius", "fahrenheit" }, terms_lo[nterms - 1]);
    const lt_is_shape = nterms >= 2 and isShapeWord(terms_lo[nterms - 1]);

    var best: ?Sent = null;
    var start: usize = 0;
    var sidx: usize = 0;
    var i: usize = 0;
    var cand_lo_buf: [512]u8 = undefined;
    var tok_starts: [128]u16 = undefined;
    var tok_ends: [128]u16 = undefined;

    while (i < text.len) {
        const c = text[i];
        if (c == '\n') {
            var merge = false;
            if (start < i and i - start <= 140) {
                var has_punct = false;
                var fi = start;
                while (fi < i) : (fi += 1) {
                    const fc = text[fi];
                    if ((fc == '.' or fc == '!' or fc == '?') and (fi + 1 >= i or text[fi + 1] == ' ' or text[fi + 1] == '\n')) {
                        has_punct = true;
                        break;
                    }
                }
                if (!has_punct) {
                    const frag = text[start..i];
                    if (std.mem.indexOfScalar(u8, frag, '\n') == null and (std.mem.indexOfScalar(u8, frag, '(') != null or std.mem.indexOf(u8, frag, "::") != null)) {
                        for (terms) |t| {
                            if (termHit(frag, t) != null) {
                                merge = true;
                                break;
                            }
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
            const len = i + 1 - start;
            eval: {
                if (len < 35 or len > 420) break :eval;
                var cand = util.trim(text[start .. i + 1]);
                if (std.mem.endsWith(u8, cand, "..")) break :eval;
                if (std.mem.indexOfScalar(u8, cand, '?') != null) break :eval;
                var disp = cand;
                if (std.mem.lastIndexOfScalar(u8, cand, '\n')) |nl| {
                    const tail = util.trim(cand[nl + 1 ..]);
                    if (tail.len >= 35 and ((tail[0] >= 'A' and tail[0] <= 'Z') or (tail[0] >= '0' and tail[0] <= '9') or tail[0] == '"')) disp = tail;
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
                if (tail_weak) break :eval;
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
                if (disp.len > 0 and (disp[0] == '"' or std.mem.startsWith(u8, disp, "- ") or std.mem.startsWith(u8, disp, "• "))) break :eval;
                if (util.containsAny(cand, &.{ "//", "->", "{", "}", "\\" })) break :eval;

                const cand_lo = util.lowerSlice(&cand_lo_buf, cand);
                const disp_off: usize = if (disp.len == cand.len) 0 else @intFromPtr(disp.ptr) - @intFromPtr(cand.ptr);
                const disp_lo = cand_lo[disp_off .. disp_off + disp.len];

                var ntoks: usize = 0;
                var first_mask: u64 = 0;
                var long_last_mask: u64 = 0;
                var tok_len_mask: u64 = 0;
                {
                    var ti_s: usize = 0;
                    while (ti_s < cand_lo.len and ntoks < 128) {
                        while (ti_s < cand_lo.len and !util.isAlnum(cand_lo[ti_s])) ti_s += 1;
                        if (ti_s >= cand_lo.len) break;
                        const tst = ti_s;
                        while (ti_s < cand_lo.len and util.isAlnum(cand_lo[ti_s])) ti_s += 1;
                        const tlen = ti_s - tst;
                        tok_starts[ntoks] = @intCast(tst);
                        tok_ends[ntoks] = @intCast(ti_s);
                        first_mask |= firstCharBit(cand_lo[tst]);
                        tok_len_mask |= @as(u64, 1) << @as(u6, @intCast(@min(tlen, 63)));
                        if (tlen >= 6) long_last_mask |= firstCharBit(cand_lo[ti_s - 1]);
                        ntoks += 1;
                    }
                }
                const t_starts = tok_starts[0..ntoks];
                const t_ends = tok_ends[0..ntoks];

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
                for (terms_lo, 0..) |tlo, ti| {
                    var hp: ?usize = null;
                    if (term_is_alnum[ti]) {
                        const has_first = (first_mask & term_first_bit[ti]) != 0;
                        const need_len7 = term_len7_mask[ti] != 0 and (tok_len_mask & term_len7_mask[ti]) != 0 and (long_last_mask & term_last_bit[ti]) != 0;
                        const stem_opt = term_stem_buf[ti];
                        const need_stem_len7 = term_stem_len7_mask[ti] != 0 and (tok_len_mask & term_stem_len7_mask[ti]) != 0 and (long_last_mask & term_stem_last_bit[ti]) != 0;
                        if (has_first or need_len7 or need_stem_len7) {
                            var exact_hp: ?usize = null;
                            var pref0_hp: ?usize = null;
                            var pref1_hp: ?usize = null;
                            var pref2_hp: ?usize = null;
                            var fuzzy_hp: ?usize = null;
                            var stem_hp: ?usize = null;
                            const n0 = tlo[0];
                            const plen1: usize = @min(6, tlo.len);
                            const plen2: usize = if (tlo.len > 5) 5 else tlo.len;
                            for (t_starts, t_ends) |st16, en16| {
                                const st: usize = st16;
                                const tok = cand_lo[st..en16];
                                if (tok[0] == n0) {
                                    if (exact_hp == null and tok.len >= tlo.len and std.mem.eql(u8, tok[0..tlo.len], tlo)) {
                                        if (tok.len == tlo.len or (cand[st + tlo.len] >= 'A' and cand[st + tlo.len] <= 'Z')) {
                                            exact_hp = st;
                                            break;
                                        }
                                    }
                                    if (tlo.len >= 3) {
                                        if (pref0_hp == null and tok.len >= tlo.len and std.mem.eql(u8, tok[0..tlo.len], tlo) and suffix_map.has(tok[tlo.len..]) and !tokenIsOtherTermLower(cand_lo, st, terms_lo, ti)) {
                                            pref0_hp = st;
                                        }
                                        if (pref0_hp == null and plen1 != tlo.len and pref1_hp == null and tok.len >= plen1 and std.mem.eql(u8, tok[0..plen1], tlo[0..plen1]) and suffix_map.has(tok[plen1..]) and !tokenIsOtherTermLower(cand_lo, st, terms_lo, ti)) {
                                            pref1_hp = st;
                                        }
                                        if (pref0_hp == null and pref1_hp == null and plen2 != plen1 and pref2_hp == null and tok.len >= plen2 and std.mem.eql(u8, tok[0..plen2], tlo[0..plen2]) and suffix_map.has(tok[plen2..]) and !tokenIsOtherTermLower(cand_lo, st, terms_lo, ti)) {
                                            pref2_hp = st;
                                        }
                                    }
                                    if (fuzzy_hp == null and tlo.len >= 4 and tok.len >= 4 and nearWordLower(tok, tlo)) {
                                        fuzzy_hp = st;
                                    }
                                    if (stem_opt) |st_s| {
                                        if (stem_hp == null and st_s.len >= 4 and tok.len >= 4 and nearWordLower(tok, st_s)) {
                                            stem_hp = st;
                                        }
                                    }
                                } else {
                                    if (need_len7 and fuzzy_hp == null and tok.len >= 6) {
                                        if (tok.len == tlo.len and std.mem.eql(u8, tok[1..], tlo[1..])) {
                                            fuzzy_hp = st;
                                        } else if (tok.len == tlo.len + 1 and tok[1] == 'h' and std.mem.eql(u8, tok[2..], tlo[1..])) {
                                            fuzzy_hp = st;
                                        } else if (tlo.len == tok.len + 1 and tlo[1] == 'h' and std.mem.eql(u8, tok[1..], tlo[2..])) {
                                            fuzzy_hp = st;
                                        }
                                    }
                                    if (need_stem_len7 and stem_hp == null and tok.len >= 6) {
                                        const st_s = stem_opt.?;
                                        if (tok.len == st_s.len and std.mem.eql(u8, tok[1..], st_s[1..])) {
                                            stem_hp = st;
                                        } else if (tok.len == st_s.len + 1 and tok[1] == 'h' and std.mem.eql(u8, tok[2..], st_s[1..])) {
                                            stem_hp = st;
                                        } else if (st_s.len == tok.len + 1 and st_s[1] == 'h' and std.mem.eql(u8, tok[1..], st_s[2..])) {
                                            stem_hp = st;
                                        }
                                    }
                                }
                            }
                            hp = exact_hp orelse pref0_hp orelse pref1_hp orelse pref2_hp;
                            if (hp == null and term_is_old[ti]) {
                                hp = termHitLower(cand, cand_lo, "age", 0) orelse termHitLower(cand, cand_lo, "aged", 0) orelse termHitLower(cand, cand_lo, "oldest", 0);
                            }
                            if (hp == null) {
                                if (term_is_superlative[ti]) {
                                    for (t_starts, t_ends) |st16, en16| {
                                        const w = cand_lo[st16..en16];
                                        if ((w.len >= 6 and std.mem.endsWith(u8, w, "est")) or std.mem.eql(u8, w, "best") or std.mem.eql(u8, w, "worst") or std.mem.eql(u8, w, "most") or std.mem.eql(u8, w, "least")) {
                                            hp = st16;
                                            break;
                                        }
                                    }
                                }
                                if (hp == null) hp = fuzzy_hp;
                                if (hp) |p| {
                                    if (tokenIsOtherTermLower(cand_lo, p, terms_lo, ti)) hp = null;
                                }
                                if (hp == null) {
                                    hp = stem_hp;
                                    if (hp) |p| {
                                        if (tokenIsOtherTermLower(cand_lo, p, terms_lo, ti)) hp = null;
                                    }
                                }
                            }
                        } else {
                            if (term_is_old[ti]) {
                                hp = termHitLower(cand, cand_lo, "age", 0) orelse termHitLower(cand, cand_lo, "aged", 0) orelse termHitLower(cand, cand_lo, "oldest", 0);
                            }
                            if (hp == null and term_is_superlative[ti]) {
                                for (t_starts, t_ends) |st16, en16| {
                                    const w = cand_lo[st16..en16];
                                    if ((w.len >= 6 and std.mem.endsWith(u8, w, "est")) or std.mem.eql(u8, w, "best") or std.mem.eql(u8, w, "worst") or std.mem.eql(u8, w, "most") or std.mem.eql(u8, w, "least")) {
                                        hp = st16;
                                        break;
                                    }
                                }
                            }
                        }
                    } else {
                        hp = termHitLower(cand, cand_lo, tlo, 0);
                        if (hp == null and tlo.len >= 3) {
                            const plens = [_]usize{ tlo.len, @min(6, tlo.len), if (tlo.len > 5) @as(usize, 5) else tlo.len };
                            for (plens, 0..) |plen, pi_l| {
                                if (hp != null) break;
                                if (plen == 0) continue;
                                if (pi_l > 0 and plen == plens[pi_l - 1]) continue;
                                var pos2: usize = 0;
                                while (std.mem.indexOfPos(u8, cand_lo, pos2, tlo[0..plen])) |p| {
                                    if (p > 0 and util.isAlnum(cand_lo[p - 1])) {
                                        pos2 = p + 1;
                                        continue;
                                    }
                                    var wend = p + plen;
                                    while (wend < cand_lo.len and util.isAlnum(cand_lo[wend])) wend += 1;
                                    const suffix = cand_lo[p + plen .. wend];
                                    var ok = suffix_map.has(suffix);
                                    if (ok and tokenIsOtherTermLower(cand_lo, p, terms_lo, ti)) ok = false;
                                    if (ok) {
                                        hp = p;
                                        break;
                                    }
                                    pos2 = p + 1;
                                }
                            }
                        }
                        if (hp == null) {
                            hp = fuzzyTermHitToks(cand_lo, t_starts, t_ends, first_mask, tlo);
                            if (hp) |p| {
                                if (tokenIsOtherTermLower(cand_lo, p, terms_lo, ti)) hp = null;
                            }
                            if (hp == null) {
                                if (term_stem_buf[ti]) |stem| {
                                    hp = fuzzyTermHitToks(cand_lo, t_starts, t_ends, first_mask, stem);
                                    if (hp) |p| {
                                        if (tokenIsOtherTermLower(cand_lo, p, terms_lo, ti)) hp = null;
                                    }
                                }
                            }
                        }
                    }
                    if (hp) |p0| {
                        var cur: ?usize = p0;
                        while (cur) |curp| {
                            if (!tokenIsOtherTermLower(cand_lo, curp, terms_lo, ti)) break;
                            cur = termHitLower(cand, cand_lo, tlo, curp + 1);
                        }
                        hp = cur;
                    }
                    if (hp) |p| {
                        var wend2 = p;
                        while (wend2 < cand_lo.len and util.isAlnum(cand_lo[wend2])) wend2 += 1;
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
                            if (cp == p) {
                                dup_pos = true;
                                break;
                            }
                        }
                        if (dup_pos) {
                            if (termHitLower(cand, cand_lo, tlo, p + 1)) |alt| {
                                var alt_dup = false;
                                for (counted_pos[0..counted_n]) |cp| {
                                    if (cp == alt) {
                                        alt_dup = true;
                                        break;
                                    }
                                }
                                if (!alt_dup) {
                                    pp = alt;
                                    dup_pos = false;
                                }
                            }
                        }
                        term_hit_flags[ti] = true;
                        hit_pos[ti] = pp;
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
                if (hits == 0) break :eval;

                if (boilerplate_pfxs.matchesLower(disp_lo)) break :eval;
                if (boilerplate_subs.matchesLower(disp_lo)) break :eval;
                for ([_][]const u8{ " the.", " a.", " an.", " to.", " and.", " or.", " of.", " is.", " are.", " with.", " for." }) |suf| {
                    if (disp_lo.len > suf.len and std.mem.eql(u8, disp_lo[disp_lo.len - suf.len ..], suf)) break :eval;
                }
                const cand_has_digit = util.anyDigit(cand);
                if (!cand_has_digit and std.mem.indexOf(u8, cand, " = ") != null) break :eval;
                if (need_digit and std.mem.indexOf(u8, disp_lo, "need to know") != null) break :eval;

                {
                    var di2: usize = 0;
                    if (util.nextTok(disp, &di2)) |ftk| {
                        if (ftk.tok[0] >= 'a' and ftk.tok[0] <= 'z' and std.mem.indexOfScalar(u8, cand, '\n') == null) {
                            var has_upper = false;
                            for (ftk.tok) |ch| {
                                if (ch >= 'A' and ch <= 'Z') {
                                    has_upper = true;
                                    break;
                                }
                            }
                            if (!has_upper) break :eval;
                        }
                        const ftk_lo = disp_lo[ftk.start .. ftk.start + ftk.tok.len];
                        if (util.inList(&.{ "it", "this", "these", "those", "they", "he", "she" }, ftk_lo)) {
                            const head_len = @min(disp.len, 40);
                            const head = disp[0..head_len];
                            const head_lo = disp_lo[0..head_len];
                            var head_has_term = false;
                            for (terms_lo, 0..) |tlo, ti| {
                                if (termHitLower(head, head_lo, tlo, 0) != null or fuzzyTermHit(head, terms[ti]) != null) {
                                    head_has_term = true;
                                    break;
                                }
                            }
                            if (!head_has_term) break :eval;
                        }
                    }
                }
                if (!generic_in_terms and generic_this_subs.matchesLower(disp_lo)) break :eval;
                {
                    var gi: usize = 1;
                    while (gi + 1 < disp.len) : (gi += 1) {
                        if (disp[gi] == '.' and disp[gi + 1] >= 'A' and disp[gi + 1] <= 'Z' and disp[gi - 1] >= 'a' and disp[gi - 1] <= 'z') break :eval;
                    }
                }
                {
                    var d0: usize = 0;
                    while (d0 < disp.len and d0 < 2 and disp[d0] >= '0' and disp[d0] <= '9') d0 += 1;
                    if (d0 >= 1 and d0 + 1 < disp.len and disp[d0] == ',' and disp[d0 + 1] == ' ') {
                        var nd: usize = 0;
                        while (d0 + 2 + nd < disp.len and disp[d0 + 2 + nd] >= '0' and disp[d0 + 2 + nd] <= '9') nd += 1;
                        if (nd == 4) break :eval;
                    }
                }
                if (has_nonascii_term) {
                    var script_ok = false;
                    var seen_nonascii = false;
                    for (terms_lo, 0..) |tlo, ti| {
                        if (term_has_nonascii[ti]) seen_nonascii = true;
                        if (seen_nonascii and (termHitLower(disp, disp_lo, tlo, 0) != null or fuzzyTermHit(disp, terms[ti]) != null)) {
                            script_ok = true;
                            break;
                        }
                    }
                    if (!script_ok) break :eval;
                }
                if (want_digit_type) {
                    var pos: usize = 0;
                    while (std.mem.indexOfPos(u8, cand_lo, pos, "type ")) |m| {
                        const j = m + 5;
                        var dig: usize = 0;
                        while (j + dig < cand.len and cand[j + dig] >= '0' and cand[j + dig] <= '9') dig += 1;
                        if (dig >= 1 and dig <= 2) {
                            const other = cand_lo[j .. j + dig];
                            var known = false;
                            for (terms_lo) |tlo| {
                                if (std.mem.eql(u8, tlo, other)) {
                                    known = true;
                                    break;
                                }
                            }
                            if (!known) break :eval;
                        }
                        pos = m + 5;
                    }
                    if (std.mem.indexOf(u8, cand_lo, "t1d") != null and !terms_has_1) break :eval;
                    if (std.mem.indexOf(u8, cand_lo, "t2d") != null and !terms_has_2) break :eval;
                }
                if (why_how) {
                    if (std.mem.indexOf(u8, cand_lo, " because ")) |bp2| {
                        const pre = cand_lo[0..bp2];
                        if (std.mem.indexOf(u8, pre, "n't") != null or std.mem.indexOf(u8, pre, "n’t") != null or std.mem.indexOf(u8, pre, " not ") != null or std.mem.indexOf(u8, pre, " never ") != null) break :eval;
                    }
                }
                if (qcolor.len > 0) {
                    const lim = @min(ntoks, 8);
                    for (t_starts[0..lim], t_ends[0..lim]) |st16, en16| {
                        const w = cand_lo[st16..en16];
                        if (util.inList(&.{ "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown", "black", "white", "gray", "grey" }, w) and !std.mem.eql(u8, w, qcolor)) break :eval;
                    }
                }
                if (std.mem.indexOf(u8, cand, "(19") != null or std.mem.indexOf(u8, cand, "(20") != null) {
                    var drun: usize = 0;
                    for (cand) |ch| {
                        if (ch >= '0' and ch <= '9') {
                            drun += 1;
                            if (drun >= 9) break :eval;
                        } else drun = 0;
                    }
                }
                if (!etym_asked and (std.mem.indexOf(u8, disp_lo, "derivation of the word") != null or std.mem.indexOf(u8, disp_lo, "etymology of the word") != null or std.mem.indexOf(u8, disp_lo, "etymology of the name") != null)) break :eval;
                if (origin_ask and origin_dispute_subs.matchesLower(disp_lo)) break :eval;
                if (nterms >= 2) {
                    for ([_][]const u8{ "flight back", "way back", "way home", "return flight", "trip back", "journey back", "heading back", "on the way back" }) |rp| {
                        if (std.mem.indexOf(u8, disp_lo, rp) == null) continue;
                        const pa = termHitLower(disp, disp_lo, terms_lo[nterms - 2], 0);
                        const pb = termHitLower(disp, disp_lo, terms_lo[nterms - 1], 0);
                        if (!(pa != null and pb != null and pa.? < pb.?)) break :eval;
                    }
                }
                {
                    var toks: usize = 0;
                    var caps: usize = 0;
                    var has_aux = false;
                    for (t_starts, t_ends) |st16, en16| {
                        const w_lo = cand_lo[st16..en16];
                        if (aux_map.has(w_lo)) has_aux = true;
                        const c0 = cand[st16];
                        if (w_lo.len >= 3 and std.ascii.isAlphabetic(c0)) {
                            toks += 1;
                            if (c0 >= 'A' and c0 <= 'Z') caps += 1;
                        }
                    }
                    if (toks >= 4 and caps * 2 >= toks and !has_aux) {
                        var has_num = false;
                        var ni: usize = 0;
                        while (ni + 1 < cand.len) : (ni += 1) {
                            if (cand[ni] >= '0' and cand[ni] <= '9' and cand[ni + 1] >= '0' and cand[ni + 1] <= '9') {
                                has_num = true;
                                break;
                            }
                        }
                        if (!has_num) break :eval;
                    }
                    if (!has_aux and disp.len > 30) {
                        if (std.mem.lastIndexOf(u8, disp, " on ")) |op| {
                            const tail = util.trim(disp[op + 4 ..]);
                            var tw: usize = 0;
                            while (tw < tail.len and tail[tw] != ' ' and tail[tw] != '.') tw += 1;
                            if (tw > 0 and tw + 2 >= tail.len and tail[0] >= 'A' and tail[0] <= 'Z') break :eval;
                        }
                    }
                }
                if (disp.len > 3 and disp[0] >= '0' and disp[0] <= '9') {
                    var ni3: usize = 0;
                    while (ni3 < disp.len and ni3 < 4 and disp[ni3] >= '0' and disp[ni3] <= '9') ni3 += 1;
                    if (ni3 < disp.len and disp[ni3] == '.') {
                        var ai = ni3 + 1;
                        while (ai < disp.len and (disp[ai] == ' ' or disp[ai] >= 0x80)) ai += 1;
                        if (ai < disp.len and disp[ai] >= 'A' and disp[ai] <= 'Z' and maxYearIn(disp[0..@min(disp.len, 70)]) > 0 and std.mem.indexOf(u8, disp_lo[0..@min(disp_lo.len, 70)], " - ") != null) break :eval;
                    }
                }
                for ([_][]const u8{ "summary: ", "abstract: " }) |mpfx| {
                    if (std.mem.startsWith(u8, disp_lo, mpfx)) {
                        const mrest = util.trim(disp_lo[mpfx.len..]);
                        if (util.startsWithAnyCi(mrest, &.{ "Learn ", "Discover ", "Explore ", "How to ", "Find ", "In this ", "This guide ", "This article ", "Use this ", "Overview ", "A guide ", "A detailed ", "A comprehensive " })) break :eval;
                    }
                }
                if (std.mem.indexOf(u8, disp, ": ")) |colon| {
                    if (colon <= 45) {
                        const hasAux = struct {
                            fn f(seg_lo: []const u8) bool {
                                var si: usize = 0;
                                while (util.nextTok(seg_lo, &si)) |tk| {
                                    if (aux_map.has(tk.tok)) return true;
                                }
                                return false;
                            }
                        }.f;
                        const after_lo = util.trim(disp_lo[colon + 2 ..]);
                        var after_commas: usize = 0;
                        for (after_lo) |ch| {
                            if (ch == ',') after_commas += 1;
                        }
                        const title_lead = std.mem.startsWith(u8, after_lo, "a ") or std.mem.startsWith(u8, after_lo, "an ") or std.mem.startsWith(u8, after_lo, "the ") or std.mem.startsWith(u8, after_lo, "this ") or std.mem.startsWith(u8, after_lo, "its ") or std.mem.startsWith(u8, after_lo, "from ") or std.mem.indexOf(u8, disp_lo[0..colon], " vs ") != null or std.mem.indexOf(u8, disp_lo[0..colon], " versus ") != null or after_commas >= 2;
                        if (title_lead and !hasAux(disp_lo[0..colon]) and !hasAux(after_lo)) break :eval;
                    }
                }
                if (nterms > 0) {
                    var ttoks: usize = 0;
                    var tmatched: usize = 0;
                    var first_tok: []const u8 = "";
                    var ti6: usize = 0;
                    while (util.nextTok(disp_lo, &ti6)) |tk| {
                        const tok = tk.tok;
                        if (tok.len < 3) continue;
                        if (first_tok.len == 0) first_tok = tok;
                        ttoks += 1;
                        for (terms_lo) |tlo| {
                            if (std.mem.eql(u8, tok, tlo) or nearWordLower(tok, tlo) or (tok.len >= 5 and tlo.len >= 5 and std.mem.startsWith(u8, tok, tlo[0..5]))) {
                                tmatched += 1;
                                break;
                            }
                        }
                    }
                    if (ttoks >= 6 and tmatched * 100 >= ttoks * 50 and first_tok.len > 0) {
                        const t0 = terms_lo[0];
                        if (std.mem.eql(u8, first_tok, t0) or nearWordLower(first_tok, t0) or (first_tok.len >= 5 and t0.len >= 5 and std.mem.startsWith(u8, first_tok, t0[0..5]))) break :eval;
                    }
                }

                if (hits >= 2 and last_hit - first_hit < 120) score += 2.0;
                var phrase_found = false;
                if (nterms >= 2) {
                    for (0..nterms - 1) |pi| {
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

                const pat_found = pat_subs.matchesLower(cand_lo);
                const strong_pat_found = strong_pat_subs.matchesLower(cand_lo);
                const causal_found = causal_subs.matchesLower(cand_lo);

                if (has_sup and !query_has_ordinal) {
                    if (!has_version_term) {
                        var fi: usize = 0;
                        if (util.nextTok(disp_lo, &fi)) |ftok| {
                            if (isSuperlativeWord(ftok.tok) and !pat_found and std.mem.indexOf(u8, disp_lo, " is ") == null and std.mem.indexOf(u8, disp_lo, " are ") == null and std.mem.indexOf(u8, disp_lo, " was ") == null and std.mem.indexOf(u8, disp_lo, " were ") == null) break :eval;
                        }
                    }
                    var prev_ordinal = false;
                    for (t_starts, t_ends) |st16, en16| {
                        const w = cand_lo[st16..en16];
                        if (prev_ordinal and isSuperlativeWord(w)) break :eval;
                        prev_ordinal = isOrdinalWord(w) or isNumericOrdinalToken(w);
                    }
                    if (!query_has_base and base_meas_subs.matchesLower(cand_lo)) break :eval;
                    if (!q_has_sea and std.mem.indexOf(u8, cand_lo, "in the sea") != null) break :eval;
                    if (!q_has_ocean and std.mem.indexOf(u8, cand_lo, "in the ocean") != null) break :eval;
                    if (!q_has_land and std.mem.indexOf(u8, cand_lo, "on land") != null) break :eval;
                    if (!q_has_air and std.mem.indexOf(u8, cand_lo, "in the air") != null) break :eval;
                    if (recent_year > 0 and (std.mem.indexOf(u8, cand_lo, "was the") != null or std.mem.indexOf(u8, cand_lo, "was once the") != null or std.mem.indexOf(u8, cand_lo, "were the") != null)) {
                        if (std.mem.indexOf(u8, cand_lo, "until ")) |up| {
                            var uy: u32 = 0;
                            var uj = up + 6;
                            while (uj < cand.len and uj < up + 10 and cand[uj] >= '0' and cand[uj] <= '9') : (uj += 1) {
                                uy = uy * 10 + (cand[uj] - '0');
                            }
                            if (uj == up + 10 and uy > 0 and uy < recent_year) break :eval;
                        }
                    }
                }

                var won_ok = false;
                if (has_won) {
                    if (std.mem.indexOf(u8, cand_lo, "to reach") != null and std.mem.indexOf(u8, cand_lo, "final") != null) break :eval;
                    if (has_recent and (std.mem.indexOf(u8, cand_lo, "had won") != null or std.mem.indexOf(u8, cand_lo, "once before") != null or std.mem.indexOf(u8, cand_lo, "previous") != null)) break :eval;
                    if (has_recent and recent_year > 0) {
                        const cy = maxYearIn(cand);
                        if (cy == 0 or cy < recent_year) break :eval;
                    }
                    if (!win_tok_subs.matchesLower(cand_lo)) break :eval;
                    var year_ok = true;
                    for (terms_lo, 0..) |tlo, ti| {
                        if (!term_is_year[ti]) continue;
                        var ci4: usize = 0;
                        while (ci4 + 4 <= cand.len) {
                            const ch = cand[ci4];
                            if (ch >= '0' and ch <= '9') {
                                var j4 = ci4;
                                while (j4 < cand.len and cand[j4] >= '0' and cand[j4] <= '9') j4 += 1;
                                if (j4 - ci4 == 4 and (std.mem.startsWith(u8, cand[ci4..j4], "19") or std.mem.startsWith(u8, cand[ci4..j4], "20")) and !std.mem.eql(u8, cand[ci4..j4], tlo)) {
                                    const historical = ci4 >= 6 and std.mem.eql(u8, cand_lo[ci4 - 6 .. ci4], "since ");
                                    if (!historical) year_ok = false;
                                }
                                ci4 = j4;
                            } else ci4 += 1;
                        }
                    }
                    if (year_ok) won_ok = true;
                    for (terms_lo, 0..) |tlo, ti| {
                        if (!term_is_year[ti]) continue;
                        if (std.mem.indexOf(u8, cand_lo, "previously") != null) break :eval;
                        if (std.mem.indexOf(u8, cand_lo, tlo) == null and std.mem.indexOf(u8, cand_lo, "final") == null and std.mem.indexOf(u8, cand_lo, "title") == null and std.mem.indexOf(u8, cand_lo, "champion") == null and std.mem.indexOf(u8, cand_lo, " won ") == null and std.mem.indexOf(u8, cand_lo, " won.") == null) break :eval;
                    }
                }
                if (want_won_year and !won_ok) break :eval;
                if (!want_fav and fav_win_subs.matchesLower(cand_lo)) break :eval;
                if (want_fav and std.mem.indexOf(u8, cand_lo, "favourit") == null and std.mem.indexOf(u8, cand_lo, "favorit") == null) break :eval;
                if (want_invented and (std.mem.indexOf(u8, cand_lo, "improved ") != null or std.mem.indexOf(u8, cand_lo, "improvement") != null)) break :eval;
                if (current_val) {
                    const cy_hi = maxYearIn(cand);
                    const cy_lo = minYearIn(cand);
                    if (cy_hi > 0 and recent_year > cy_hi + 2) break :eval;
                    if (cy_lo > 0 and cy_hi > cy_lo + 10) break :eval;
                }
                if (is_diff) {
                    var diff_ok = diff_kw_subs.matchesLower(cand_lo) or (hits >= 2 and (pat_found or std.mem.indexOf(u8, cand_lo, "n't") != null or std.mem.indexOf(u8, cand_lo, "n’t") != null or std.mem.indexOf(u8, cand_lo, " does not ") != null or std.mem.indexOf(u8, cand_lo, " is not ") != null or std.mem.indexOf(u8, cand_lo, " are not ") != null));
                    if (!diff_ok) {
                        for (t_starts, t_ends) |st16, en16| {
                            if (util.inList(&.{ "differ", "differs", "differed", "different", "differing", "differently" }, cand_lo[st16..en16])) {
                                diff_ok = true;
                                break;
                            }
                        }
                    }
                    if (!diff_ok) break :eval;
                }

                var digit_ok = false;
                var year_tok = false;
                if (need_digit or want_date or date_ask) {
                    for (t_starts, t_ends) |st16, en16| {
                        const tok = cand_lo[st16..en16];
                        const tok_digit = util.anyDigit(tok);
                        if (tok.len == 4 and util.allDigits(tok)) year_tok = true;
                        if (!need_digit or digit_ok) continue;
                        if (!tok_digit and !num_word_map.has(tok)) continue;
                        if (tok.len == 4 and (std.mem.startsWith(u8, tok, "19") or std.mem.startsWith(u8, tok, "20")) and util.allDigits(tok)) continue;
                        var is_term = false;
                        for (terms_lo) |tlo| {
                            if (std.mem.eql(u8, tlo, tok)) {
                                is_term = true;
                                break;
                            }
                        }
                        if (!is_term and (!tok_digit or tok.len == 1)) {
                            const tokMatches = struct {
                                fn f(w: []const u8, t: []const u8) bool {
                                    if (std.mem.eql(u8, w, t)) return true;
                                    if (w.len == t.len + 1 and std.mem.eql(u8, w[0..t.len], t) and w[t.len] == 's') return true;
                                    if (t.len == w.len + 1 and std.mem.eql(u8, t[0..w.len], w) and t[w.len] == 's') return true;
                                    const m = @min(w.len, t.len);
                                    var p: usize = 0;
                                    while (p < m and w[p] == t[p]) p += 1;
                                    if (p >= 4 and p + 2 >= m) return true;
                                    return false;
                                }
                            }.f;
                            var pe: usize = st16;
                            while (pe > 0 and !util.isAlnum(cand_lo[pe - 1])) pe -= 1;
                            var ps = pe;
                            while (ps > 0 and util.isAlnum(cand_lo[ps - 1])) ps -= 1;
                            var ns: usize = en16;
                            while (ns < cand_lo.len and !util.isAlnum(cand_lo[ns])) ns += 1;
                            var ne = ns;
                            while (ne < cand_lo.len and util.isAlnum(cand_lo[ne])) ne += 1;
                            var adjacent = false;
                            for (terms_lo) |tlo| {
                                if (tokMatches(cand_lo[ps..pe], tlo) or tokMatches(cand_lo[ns..ne], tlo)) {
                                    adjacent = true;
                                    break;
                                }
                            }
                            if (!adjacent) continue;
                        }
                        if (!is_term) digit_ok = true;
                    }
                }
                if (want_date) {
                    digit_ok = year_tok or month_subs.matchesLower(cand_lo);
                }
                if (need_digit) {
                    if (want_len or want_mass or want_time or want_money) {
                        var unit_ok = false;
                        var prev_has_digit = false;
                        var prev_tok: []const u8 = "";
                        var prevprev_tok: []const u8 = "";
                        for (t_starts, t_ends) |st16, en16| {
                            const uw = cand_lo[st16..en16];
                            var uw_is_unit = false;
                            if (want_len and util.inList(&.{ "m", "metre", "metres", "meter", "meters", "ft", "foot", "feet", "yard", "yards", "inch", "inches", "cm", "mm", "km", "kilometer", "kilometers", "kilometre", "kilometres", "mile", "miles", "mph", "kph" }, uw)) uw_is_unit = true;
                            if (want_mass and util.inList(&.{ "kg", "kilogram", "kilograms", "g", "gram", "grams", "mg", "lb", "lbs", "pound", "pounds", "ton", "tons", "tonne", "tonnes", "ounce", "ounces", "oz" }, uw)) uw_is_unit = true;
                            if (want_time and util.inList(&.{ "year", "years", "month", "months", "day", "days", "hour", "hours", "minute", "minutes", "second", "seconds", "week", "weeks" }, uw)) uw_is_unit = true;
                            if (want_time and terms_has_old and !std.mem.eql(u8, uw, "year") and !std.mem.eql(u8, uw, "years")) uw_is_unit = false;
                            if (want_money and util.inList(&.{ "usd", "dollars", "dollar", "euros", "euro", "pounds", "pound", "gbp", "eur", "cents", "cent" }, uw)) uw_is_unit = true;
                            if (uw_is_unit and prev_has_digit and !std.mem.eql(u8, prevprev_tok, "age") and !std.mem.eql(u8, prevprev_tok, "ages") and !std.mem.eql(u8, prevprev_tok, "aged")) {
                                unit_ok = true;
                                break;
                            }
                            prev_has_digit = num_word_map.has(uw) or util.anyDigit(uw);
                            prevprev_tok = prev_tok;
                            prev_tok = uw;
                        }
                        if (want_money and !unit_ok) {
                            var mi: usize = 0;
                            while (mi + 1 < cand.len) : (mi += 1) {
                                if (cand[mi] == '$' and cand[mi + 1] >= '0' and cand[mi + 1] <= '9') {
                                    unit_ok = true;
                                    break;
                                }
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
                                    if (!(mj + 2 < cand.len and std.mem.eql(u8, cand_lo[mj..][0..3], "off") and (mj + 3 >= cand.len or !util.isAlnum(cand[mj + 3])))) all_off = false;
                                    mi2 = mj;
                                } else mi2 += 1;
                            }
                            if (any_amt and all_off) unit_ok = false;
                        }
                        digit_ok = unit_ok;
                        if (unit_ok and wants_last) {
                            if (!dur_ctx_subs.matchesLower(cand_lo)) digit_ok = false;
                            if (std.mem.indexOf(u8, cand_lo, "long covid") != null or std.mem.indexOf(u8, cand_lo, "long-covid") != null) digit_ok = false;
                        }
                    }
                    if (!digit_ok) break :eval;
                    for (terms[0..nterms], 0..) |t, ti| {
                        if (t.len < 3) continue;
                        if (term_is_all_digits[ti] and !term_hit_flags[ti]) break :eval;
                    }
                }

                var proper_ok = true;
                if (terms.len <= 4) {
                    for (terms[0..nterms], 0..) |t, ti| {
                        if (ti == 0 or t.len < 2 or t[0] < 'A' or t[0] > 'Z') continue;
                        if (!term_hit_flags[ti]) {
                            proper_ok = false;
                            break;
                        }
                    }
                }
                if (!last_term_ok and lt_is_year) last_term_ok = true;
                if (want_version) {
                    var dotted = false;
                    var vi: usize = 0;
                    while (vi + 2 < cand.len) : (vi += 1) {
                        if (cand[vi] >= '0' and cand[vi] <= '9' and cand[vi + 1] == '.' and cand[vi + 2] >= '0' and cand[vi + 2] <= '9') {
                            dotted = true;
                            break;
                        }
                    }
                    if (!dotted and (want_number or std.mem.indexOf(u8, cand_lo, "version") == null)) break :eval;
                    if (want_number and dotted and (max_ver[0] != 0 or max_ver[1] != 0)) {
                        const cv = util.versionParts(cand);
                        const older = cv[0] == max_ver[0] and util.verOrd(cv, max_ver) == .lt;
                        if (older) break :eval;
                        last_term_ok = true;
                        proper_ok = true;
                    }
                    if (want_number and upcoming_subs.matchesLower(cand_lo)) break :eval;
                }
                if (!proper_ok) break :eval;

                if (hits >= min_hits_req and (terms.len >= 5 or (terms.len >= 3 and term_hit_flags[0]))) last_term_ok = true;
                if (!last_term_ok and hits >= min_hits_req and lt_is_lt3) last_term_ok = true;
                if (!last_term_ok and strong_pat_found and hits >= min_hits_req and terms.len >= 2) last_term_ok = true;
                if (!last_term_ok and lt_is_lt4 and hits == 1 and pat_found and term_hit_flags[0] and !term_hit_flags[1]) last_term_ok = true;
                if (!last_term_ok and lt_is_lt5 and hits == 1 and strong_pat_found and term_hit_flags[0] and !term_hit_flags[1]) last_term_ok = true;
                if (!last_term_ok and phrase_found and pat_found and hits >= min_hits_req) last_term_ok = true;
                if (!last_term_ok and need_digit and cand_has_digit and lt_is_unit) last_term_ok = true;
                if (!last_term_ok and why_how and causal_found and hits >= 1) last_term_ok = true;
                if (!last_term_ok and hits >= min_hits_req and lt_is_shape) last_term_ok = true;
                if (!last_term_ok) break :eval;

                var last2_ok = false;
                if (nterms >= 2 and hits >= 2) {
                    const li = nterms - 1;
                    if (term_hit_flags[li] and term_hit_flags[li - 1]) last2_ok = true;
                }
                if (!(hits >= min_hits_req or (terms.len == 2 and hits == 1 and pat_found) or (terms.len == 2 and hits == 1 and causal_found) or (hits >= 1 and hits + 1 >= min_hits_req and min_hits_req <= 2 and strong_pat_found) or (why_how and causal_found and hits >= 1 and terms.len >= 2 and terms.len <= 6) or (won_ok and hits >= 2) or (last2_ok and hits + 1 >= min_hits_req))) break :eval;

                if (nterms >= 3 and distinct_total >= 2) {
                    var distinct_hit: usize = 0;
                    for (terms_lo, 0..) |tlo, ti| {
                        if (!term_is_distinct[ti]) continue;
                        if (termHitLower(cand, cand_lo, tlo, 0) != null or fuzzyTermHitToks(cand_lo, t_starts, t_ends, first_mask, tlo) != null) distinct_hit += 1;
                    }
                    if (distinct_hit == 0) break :eval;
                    if (distinct_total >= 3 and distinct_hit < 3) {
                        const lia = nterms - 2;
                        const lib = nterms - 1;
                        if (term_is_distinct[lia] and term_is_distinct[lib] and !isShapeWord(terms_lo[lia]) and !isShapeWord(terms_lo[lib])) {
                            const ha = termHitLower(cand, cand_lo, terms_lo[lia], 0) != null or fuzzyTermHitToks(cand_lo, t_starts, t_ends, first_mask, terms_lo[lia]) != null;
                            const hb = termHitLower(cand, cand_lo, terms_lo[lib], 0) != null or fuzzyTermHitToks(cand_lo, t_starts, t_ends, first_mask, terms_lo[lib]) != null;
                            if (!ha and !hb) break :eval;
                        }
                    }
                }

                if (cand_has_digit and need_digit) {
                    score += 1.5;
                    var last_d: usize = std.math.maxInt(usize);
                    var last_t: usize = std.math.maxInt(usize);
                    var digit_near_term = false;
                    for (t_starts, t_ends, 0..) |st16, en16, tidx| {
                        const w = cand_lo[st16..en16];
                        const isdig = util.anyDigit(w);
                        var isterm = false;
                        if (!isdig) {
                            for (terms_lo) |tlo| {
                                if (std.mem.eql(u8, w, tlo) or nearWordLower(w, tlo)) {
                                    isterm = true;
                                    break;
                                }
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
                    }
                    if (digit_near_term) score += 2.0;
                }
                if (date_ask and !year_tok) score -= 4.0;
                if (query_not) {
                    var cand_not = false;
                    for (t_starts, t_ends) |st16, en16| {
                        const nw = cand_lo[st16..en16];
                        if (std.mem.eql(u8, nw, "not") or std.mem.eql(u8, nw, "no") or std.mem.eql(u8, nw, "never")) {
                            cand_not = true;
                            break;
                        }
                        if (en16 + 1 < cand_lo.len and cand_lo[en16] == '\'' and cand_lo[en16 + 1] == 't') {
                            cand_not = true;
                            break;
                        }
                    }
                    if (!cand_not) score -= 6.0;
                }
                if (nterms >= 3) {
                    var tail_missing: usize = 0;
                    for (terms_lo[nterms - 2 ..], 0..) |tlo, j| {
                        const ti = nterms - 2 + j;
                        if (tlo.len < 4 or isShapeWord(tlo)) continue;
                        if (!term_hit_flags[ti]) tail_missing += 1;
                    }
                    const per_missing: f32 = if (cand_has_digit) 1.5 else 3.0;
                    score -= @as(f32, @floatFromInt(tail_missing)) * per_missing;
                }
                {
                    var has_aux2 = false;
                    var ti7: usize = 0;
                    while (util.nextTok(disp_lo, &ti7)) |tk| {
                        if (aux2_map.has(tk.tok)) {
                            has_aux2 = true;
                            break;
                        }
                    }
                    if (!has_aux2 and !pat_found and !causal_found) {
                        var commas2: usize = 0;
                        for (disp) |ch| {
                            if (ch == ',') commas2 += 1;
                        }
                        var dt = util.trim(disp);
                        if (dt.len > 0 and dt[dt.len - 1] == '.') dt = dt[0 .. dt.len - 1];
                        const tail_year = dt.len >= 4 and util.allDigits(dt[dt.len - 4 ..]) and (dt.len == 4 or dt[dt.len - 5] == ' ');
                        var temporal_open = false;
                        {
                            var vi2: usize = 0;
                            if (util.nextTok(disp_lo, &vi2)) |tk| {
                                if (std.mem.eql(u8, tk.tok, "today") or std.mem.eql(u8, tk.tok, "today's") or std.mem.eql(u8, tk.tok, "tonight") or std.mem.eql(u8, tk.tok, "tonight's") or std.mem.eql(u8, tk.tok, "now") or std.mem.eql(u8, tk.tok, "currently")) temporal_open = true;
                            }
                        }
                        if (commas2 >= 3 or tail_year or temporal_open) score -= 4.0;
                    }
                }
                if (pat_found) score += 2.0;
                if (want_date and year_tok) {
                    var ev_hit = false;
                    for ([_][]const u8{ "built", "founded", "opened", "completed", "constructed", "released", "published", "born", "established", "formed", "created" }) |ev| {
                        if (ev_hit) break;
                        var epos: usize = 0;
                        while (std.mem.indexOfPos(u8, cand_lo, epos, ev)) |m| {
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
                            if (ypos < we and (nterms == 0 or termHitLower(cand[0..ypos], cand_lo[0..ypos], terms_lo[0], 0) != null or fuzzyTermHit(cand[0..ypos], terms[0]) != null)) {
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
                    const first_tok = if (util.nextTok(disp_lo, &ti)) |tk| tk.tok else "";
                    if (nterms > 0 and (std.mem.eql(u8, first_tok, terms_lo[0]) or fuzzyTermHit(first_tok, terms[0]) != null)) score += 3.0;
                    if (nterms >= 2 and (std.mem.eql(u8, first_tok, terms_lo[nterms - 1]) or fuzzyTermHit(first_tok, terms[nterms - 1]) != null)) score += 1.5;
                }
                if (causal_found and why_how and nterms >= 2 and !has_many_much) score += 5.0;
                if (penalty_pfxs1.matchesLower(disp_lo)) score -= 3.0;
                if (is_snip and std.mem.indexOfScalar(u8, text, '?') != null) score -= 3.0;
                if (penalty_pfxs2.matchesLower(disp_lo)) score -= 2.5;
                if (disp.len > 5 and std.ascii.isDigit(disp[0]) and std.ascii.isDigit(disp[1]) and std.ascii.isDigit(disp[2]) and std.ascii.isDigit(disp[3]) and disp[4] == ':') score -= 3.0;
                score -= @as(f32, @floatFromInt(cand.len)) / 90.0;
                if (cand.len > 320) score -= 3.0 else if (cand.len > 220) score -= 1.5;
                if (!is_snip) {
                    if (start < 300) score += 3.0 else if (start < 1200) score += 1.0;
                }
                if (best == null or score > best.?.score) best = .{ .score = score, .text = disp, .doc = 0, .hits = hits, .pat = pat_found or causal_found, .tail = last2_ok, .spat = strong_pat_found, .won = won_ok };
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
