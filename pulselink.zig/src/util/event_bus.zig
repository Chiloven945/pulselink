const std = @import("std");

/// A bounded, broadcast event bus for value types.
///
/// Publishing never blocks. If a subscriber's queue is full, the event is
/// dropped for that subscriber; callers that need the latest state should read
/// the owning object's state snapshot as well.
pub fn EventBus(comptime T: type) type {
    return struct {
        allocator: std.mem.Allocator,
        mutex: IoMutex = .init,
        subscribers: std.ArrayList(*Subscriber) = .empty,

        const Self = @This();
        const Io = std.Io;
        const IoMutex = Io.Mutex;

        pub const Subscriber = struct {
            bus: ?*Self,
            allocator: std.mem.Allocator,
            queue: Io.Queue(T),
            buffer: []T,

            pub fn next(self: *Subscriber, io: Io) !?T {
                return self.queue.getOne(io) catch |err| switch (err) {
                    error.Closed, error.Canceled => null,
                };
            }

            pub fn deinit(self: *Subscriber, io: Io) void {
                if (self.bus) |bus| bus.remove(self, io);
                self.queue.close(io);
                self.allocator.free(self.buffer);
                self.allocator.destroy(self);
            }
        };

        pub fn init(allocator: std.mem.Allocator) Self {
            return .{ .allocator = allocator };
        }

        pub fn deinit(self: *Self, io: Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (self.subscribers.items) |subscriber| {
                subscriber.bus = null;
                subscriber.queue.close(io);
            }
            self.subscribers.deinit(self.allocator);
        }

        pub fn subscribe(self: *Self, io: Io, allocator: std.mem.Allocator, capacity: usize) !*Subscriber {
            if (capacity == 0) return error.InvalidCapacity;
            const buffer = try allocator.alloc(T, capacity);
            errdefer allocator.free(buffer);
            const subscriber = try allocator.create(Subscriber);
            errdefer allocator.destroy(subscriber);
            subscriber.* = .{
                .bus = self,
                .allocator = allocator,
                .queue = .init(buffer),
                .buffer = buffer,
            };
            self.mutex.lockUncancelable(io);
            errdefer self.mutex.unlock(io);
            try self.subscribers.append(self.allocator, subscriber);
            self.mutex.unlock(io);
            return subscriber;
        }

        pub fn publish(self: *Self, io: Io, event: T) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (self.subscribers.items) |subscriber| {
                _ = subscriber.queue.put(io, &.{event}, 0) catch {};
            }
        }

        fn remove(self: *Self, subscriber: *Subscriber, io: Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (self.subscribers.items, 0..) |candidate, index| {
                if (candidate == subscriber) {
                    _ = self.subscribers.orderedRemove(index);
                    subscriber.bus = null;
                    return;
                }
            }
        }
    };
}

test "broadcast event bus" {
    const Bus = EventBus(u32);
    var bus = Bus.init(std.testing.allocator);
    defer bus.deinit(std.testing.io);
    const subscriber = try bus.subscribe(std.testing.io, std.testing.allocator, 4);
    defer subscriber.deinit(std.testing.io);
    bus.publish(std.testing.io, 7);
    try std.testing.expectEqual(@as(?u32, 7), try subscriber.next(std.testing.io));
}
