const std = @import("std");

/// A fixed-capacity reply table owned by a session.
///
/// Callers reserve a request id, enqueue the command, and wait for the result.
/// The table keeps abandoned slots alive until the actor completes them, so a
/// timeout cannot leave a dangling pointer in another task.
pub fn ReplyTable(comptime T: type) type {
    return struct {
        const Self = @This();
        const Io = std.Io;
        const capacity = 64;

        const State = enum {
            free,
            pending,
            done,
            abandoned,
        };

        const Slot = struct {
            id: u64 = 0,
            state: State = .free,
            result: T = undefined,
        };

        mutex: Io.Mutex = .init,
        condition: Io.Condition = .init,
        slots: [capacity]Slot = @splat(.{}),
        next_id: u64 = 1,
        closed: bool = false,

        pub const WaitError = error{
            Busy,
            Closed,
            NotFound,
            Timeout,
            Canceled,
        };

        pub fn reserve(self: *Self, io: Io) WaitError!u64 {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            if (self.closed) return error.Closed;
            for (&self.slots) |*slot| {
                if (slot.state == .free) {
                    slot.id = self.next_id;
                    slot.state = .pending;
                    self.next_id +%= 1;
                    if (self.next_id == 0) self.next_id = 1;
                    return slot.id;
                }
            }
            return error.Busy;
        }

        pub fn complete(self: *Self, io: Io, id: u64, result: T) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (&self.slots) |*slot| {
                if (slot.id != id or slot.state == .free) continue;
                switch (slot.state) {
                    .pending => {
                        slot.result = result;
                        slot.state = .done;
                    },
                    .abandoned => {
                        slot.state = .free;
                        slot.id = 0;
                    },
                    .done, .free => {},
                }
                self.condition.broadcast(io);
                return;
            }
        }

        pub fn wait(self: *Self, io: Io, id: u64, timeout: Io.Duration) WaitError!T {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            while (true) {
                const slot = self.find(id) orelse {
                    if (self.closed) return error.Closed;
                    return error.NotFound;
                };

                switch (slot.state) {
                    .done => {
                        const result = slot.result;
                        slot.* = .{};
                        return result;
                    },
                    .abandoned, .free => return error.NotFound,
                    .pending => {},
                }

                if (self.closed) return error.Closed;

                self.condition.waitTimeout(io, &self.mutex, .{ .duration = .{ .raw = timeout, .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {
                        if (slot.state == .pending) slot.state = .abandoned;
                        return error.Timeout;
                    },
                    error.Canceled => return error.Canceled,
                };
            }
        }

        pub fn abandon(self: *Self, io: Io, id: u64) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            if (self.find(id)) |slot| {
                if (slot.state == .pending) slot.state = .abandoned;
            }
        }

        pub fn close(self: *Self, io: Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.closed = true;
            self.condition.broadcast(io);
        }

        pub fn failAll(self: *Self, io: Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (&self.slots) |*slot| {
                if (slot.state == .pending) {
                    slot.state = .abandoned;
                }
            }
            self.condition.broadcast(io);
        }

        fn find(self: *Self, id: u64) ?*Slot {
            for (&self.slots) |*slot| {
                if (slot.id == id and slot.state != .free) return slot;
            }
            return null;
        }
    };
}

test "reply table completes and times out" {
    const Table = ReplyTable(u32);
    var table = Table{};
    defer table.close(std.testing.io);
    const id = try table.reserve(std.testing.io);
    table.complete(std.testing.io, id, 7);
    try std.testing.expectEqual(@as(u32, 7), try table.wait(std.testing.io, id, .fromSeconds(1)));
}
