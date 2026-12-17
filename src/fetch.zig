const std = @import("std");
const util = @import("util.zig");

pub const Fetched = struct { status: std.http.Status, body: []const u8 };
pub fn statusOk(s: std.http.Status) bool {
    const c = @backingInt(s);
    return c >= 200 and c < 400;
}
pub fn get(url: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = util.ACCEPT }});
}
pub fn getAccept(url: []const u8, accept: []const u8) !Fetched {
    return fetchH(url, &.{.{ .name = "Accept", .value = accept }});
}
pub fn getBody(url: []const u8) ?[]const u8 {
    const f = get(url) catch return null;
    return if (statusOk(f.status)) f.body else null;
}
pub const FETCH_TIMEOUT_MS: u64 = 10_000;
pub const FETCH_TIMEOUT_NS: i96 = FETCH_TIMEOUT_MS * std.time.ns_per_ms;

fn markDone(done: *std.Io.Event) void {
    done.set(util.g_client.io);
}

pub fn waitDoneMs(done: *std.Io.Event, timeout_ms: u64) bool {
    if (done.isSet()) return true;
    const ns: i96 = @as(i96, timeout_ms) * std.time.ns_per_ms;
    done.waitTimeout(util.g_client.io, .{ .duration = .{ .raw = .{ .nanoseconds = ns }, .clock = .awake } }) catch {};
    return done.isSet();
}
pub fn waitDone(done: *std.Io.Event) bool {
    return waitDoneMs(done, FETCH_TIMEOUT_MS);
}
pub const FetchSlot = struct {
    url: []const u8,
    extra: []const std.http.Header,
    result: ?Fetched = null,
    done: std.Io.Event = .unset,
};
pub var g_hook: ?*const fn (url: []const u8, extra: []const std.http.Header) anyerror!Fetched = null;
pub var g_redirect_hook: ?*const fn (url: []const u8) ?[]const u8 = null;

pub fn fetchWorker(slot: *FetchSlot) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    util.g_alloc = arena.allocator();
    slot.result = fetchDirect(slot.url, slot.extra) catch null;
    markDone(&slot.done);
}
pub fn fetchDirect(url: []const u8, extra: []const std.http.Header) !Fetched {
    if (g_hook) |h| return h(url, extra);
    var aw = std.Io.Writer.Allocating.init(util.g_alloc);
    const r = try util.g_client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
        .headers = .{ .user_agent = .{ .override = util.UA } },
        .extra_headers = extra,
    });
    return .{ .status = r.status, .body = aw.written() };
}
pub fn fetchH(url: []const u8, extra: []const std.http.Header) !Fetched {
    const slot = util.g_alloc.create(FetchSlot) catch return fetchDirect(url, extra);
    slot.* = .{ .url = url, .extra = extra };
    if (std.Thread.spawn(.{}, fetchWorker, .{slot})) |th| {
        th.detach();
    } else |_| {
        return fetchDirect(url, extra);
    }
    if (waitDone(&slot.done)) {
        if (slot.result) |r| {
            if (statusOk(r.status)) util.g_any_ok.store(true, .release);
            return r;
        }
    }
    return error.Timeout;
}
pub const RedirSlot = struct {
    url: []const u8,
    result: ?[]const u8 = null,
    done: std.Io.Event = .unset,
};
pub fn redirWorker(slot: *RedirSlot) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    util.g_alloc = arena.allocator();
    slot.result = resolveRedirectDirect(slot.url);
    markDone(&slot.done);
}
pub fn resolveRedirectDirect(url: []const u8) ?[]const u8 {
    if (g_redirect_hook) |h| return h(url);
    const uri = std.Uri.parse(url) catch return null;
    var req = util.g_client.request(.GET, uri, .{
        .redirect_behavior = .unhandled,
        .headers = .{ .user_agent = .{ .override = util.UA } },
    }) catch return null;
    defer req.deinit();
    req.sendBodiless() catch return null;
    var buf: [8192]u8 = undefined;
    const res = req.receiveHead(&buf) catch return null;
    const loc = res.head.location orelse return null;
    return util.g_alloc.dupe(u8, loc) catch return null;
}
pub fn resolveRedirect(url: []const u8) ?[]const u8 {
    const slot = util.g_alloc.create(RedirSlot) catch return resolveRedirectDirect(url);
    slot.* = .{ .url = url };
    if (std.Thread.spawn(.{}, redirWorker, .{slot})) |th| {
        th.detach();
    } else |_| {
        return resolveRedirectDirect(url);
    }
    if (waitDone(&slot.done)) return slot.result;
    return null;
}

pub const ParallelSlot = struct {
    url: []const u8 = "",
    extra: []const std.http.Header = &.{},
    kind: enum { fetch, redirect } = .fetch,
    post_process: ?*const fn (*ParallelSlot) void = null,
    status: ?std.http.Status = null,
    body: []const u8 = "",
    page_title: []const u8 = "",
    page_text: []const u8 = "",
    page_ok: bool = false,
    location: ?[]const u8 = null,
    done: std.Io.Event = .unset,
};

fn parallelWorker(slot: *ParallelSlot) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const alloc = arena.allocator();
    util.g_alloc = alloc;
    const client = &util.g_client;
    switch (slot.kind) {
        .fetch => {
            if (g_hook) |h| {
                if (h(slot.url, slot.extra)) |f| {
                    slot.status = f.status;
                    slot.body = f.body;
                } else |_| {}
            } else {
                var aw = std.Io.Writer.Allocating.init(alloc);
                if (client.fetch(.{
                    .location = .{ .url = slot.url },
                    .response_writer = &aw.writer,
                    .headers = .{ .user_agent = .{ .override = util.UA } },
                    .extra_headers = slot.extra,
                })) |r| {
                    slot.status = r.status;
                    slot.body = aw.written();
                } else |_| {}
            }
            if (slot.post_process) |pp| pp(slot);
        },
        .redirect => {
            if (g_redirect_hook) |h| {
                slot.location = h(slot.url);
            } else if (std.Uri.parse(slot.url)) |uri| {
                var req = client.request(.GET, uri, .{
                    .redirect_behavior = .unhandled,
                    .headers = .{ .user_agent = .{ .override = util.UA } },
                }) catch {
                    markDone(&slot.done);
                    return;
                };
                req.sendBodiless() catch {
                    req.deinit();
                    markDone(&slot.done);
                    return;
                };
                var buf: [8192]u8 = undefined;
                if (req.receiveHead(&buf)) |res| {
                    if (res.head.location) |loc| slot.location = alloc.dupe(u8, loc) catch null;
                } else |_| {}
                req.deinit();
            } else |_| {}
        },
    }
    markDone(&slot.done);
}

pub fn fetchMany(slots: []ParallelSlot) void {
    for (slots) |*slot| {
        if (std.Thread.spawn(.{}, parallelWorker, .{slot})) |th| {
            th.detach();
        } else |_| {
            parallelWorker(slot);
        }
    }
}

pub fn waitOneMs(slot: *ParallelSlot, timeout_ms: u64) void {
    _ = waitDoneMs(&slot.done, timeout_ms);
}

pub fn waitOne(slot: *ParallelSlot) void {
    _ = waitDone(&slot.done);
}

pub fn waitManyMs(slots: []ParallelSlot, timeout_ms: u64) void {
    if (slots.len == 0) return;
    const io = util.g_client.io;
    const ns: i96 = @as(i96, timeout_ms) * std.time.ns_per_ms;
    const deadline: std.Io.Timeout = .{ .deadline = .{
        .raw = std.Io.Clock.now(.awake, io).addDuration(.{ .nanoseconds = ns }),
        .clock = .awake,
    } };
    for (slots) |*slot| {
        if (!slot.done.isSet()) {
            slot.done.waitTimeout(io, deadline) catch return;
        }
    }
}

pub fn waitMany(slots: []ParallelSlot) void {
    waitManyMs(slots, FETCH_TIMEOUT_MS);
}

pub fn slotDone(slot: *ParallelSlot) bool {
    return slot.done.isSet();
}
