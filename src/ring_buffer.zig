const std = @import("std");

/// A circular buffer designed for Bf-tree implementations.
/// It maintains two distinct sections:
/// 1. **In-place Update Section**: The active region where new data is appended and can be modified.
/// 2. **Submitting to Disk Section**: The frozen region that is currently being flushed to disk.
///
/// The buffer operates with three pointers:
/// - `tail`: Start of the "Submitting" section (oldest data).
/// - `flush_head`: End of the "Submitting" section / Start of the "In-place" section.
/// - `head`: End of the "In-place" section (newest data).
pub fn RingBuffer(comptime T: type, comptime capacity: usize) type {
    return struct {
        const MAX_SIZE = 48;
        
        const Node = struct {
            data: std.ArrayList(T),
            dirty: bool,
            ref_count: usize,
            valid: bool,
        };

        allocator: std.mem.Allocator,
        buffer: [capacity]Node = undefined,
        head: usize = 0,           // Eviction point
        flush_boundary: usize = 0, 
        tail: usize = 0,           // Insertion point
        count: usize = 0,

        const Self = @This();

        pub fn init(allocator: std.mem.Allocator) Self {
            var self = Self{
                .allocator = allocator,
                .head = 0,
                .flush_boundary = 0,
                .tail = 0,
                .count = 0,
            };
            // Initialize buffer to invalid state to ensure we don't deinit undefined memory
            for (&self.buffer) |*node| {
                node.valid = false;
            }
            return self;
        }

        pub fn deinit(self: *Self) void {
            for (&self.buffer) |*node| {
                if (node.valid) {
                    node.data.deinit(self.allocator);
                    node.valid = false;
                }
            }
        }

        /// Appends a new node with a single item at the tail.
        pub fn append(self: *Self, item: T) !usize {
            if (self.count == capacity) {
                // Buffer full, strictly evict head
                const head_node = &self.buffer[self.head];
                
                // Evict
                if (head_node.valid) {
                    if (head_node.dirty) {
                        self.save_to_disk(head_node.data.items);
                    }
                    head_node.data.deinit(self.allocator);
                    head_node.valid = false;
                }
                
                self.advance_head();
                self.count -= 1;
            }

            // Create new list with capacity 1 (exponential growth handled by ArrayList)
            var list = try std.ArrayList(T).initCapacity(self.allocator, 1);
            try list.append(self.allocator, item);

            // Check size immediately (unlikely > 48 for 1 item, but consistent logic)
            if (list.items.len > MAX_SIZE) {
                self.save_to_disk(list.items);
                list.deinit(self.allocator);
                // We consumed the slot but it's immediately evicted.
                // We still advance tail, but mark valid=false?
                // Or we just don't insert?
                // Better to insert as invalid or just handle it.
                // If we don't insert, we return an error or special index?
                // Let's assume valid=false, effectively "gone to disk".
                self.buffer[self.tail] = Node{
                    .data = undefined, // Won't be accessed
                    .dirty = false,
                    .ref_count = 0,
                    .valid = false,
                };
            } else {
                self.buffer[self.tail] = Node{
                    .data = list,
                    .dirty = true,
                    .ref_count = 0,
                    .valid = true,
                };
            }
            
            const inserted_index = self.tail;
            self.advance_tail();
            self.count += 1;
            
            return inserted_index;
        }
        
        /// Adds a record to the node at `index`.
        pub fn update(self: *Self, index: usize, record: T) !usize {
            if (index >= capacity) return error.IndexOutOfBounds;
            
            // Check if Hot
            const is_hot = self.is_index_in_range(index, self.flush_boundary, self.tail);
            
            // Target node pointer
            var target_node: *Node = undefined;
            var target_idx: usize = undefined;

            if (is_hot) {
                if (!self.buffer[index].valid) return error.InvalidNode; // Accessing evicted node
                target_node = &self.buffer[index];
                target_idx = index;
            } else {
                // Cold -> Move to Hot
                if (!self.buffer[index].valid) return error.InvalidNode;
                
                // Move logic:
                // 1. Check space (calls eviction if needed)
                // Note: append() creates a NEW node. We want to MOVE existing data.
                // We'll replicate append logic but with existing data.
                
                if (self.count == capacity) {
                     // Evict head
                    const head_node = &self.buffer[self.head];
                    if (head_node.valid) {
                         if (head_node.dirty) self.save_to_disk(head_node.data.items);
                         head_node.data.deinit(self.allocator);
                         head_node.valid = false;
                    }
                    self.advance_head();
                    self.count -= 1;
                }
                
                // Move data to tail
                self.buffer[self.tail] = self.buffer[index]; // Struct copy (ownership transfer)
                self.buffer[index].valid = false; // Old slot invalid (don't deinit data!)
                
                target_node = &self.buffer[self.tail];
                target_idx = self.tail;
                
                self.advance_tail();
                self.count += 1;
            }

            // Perform Update
            try target_node.data.append(self.allocator, record);
            target_node.dirty = true;
            target_node.ref_count += 1;

            // Check Size Eviction
            if (target_node.data.items.len > MAX_SIZE) {
                self.save_to_disk(target_node.data.items);
                target_node.data.deinit(self.allocator);
                target_node.valid = false;
            }
            
            return target_idx;
        }
        
        pub fn get(self: *Self, index: usize) ?[]const T {
             if (self.buffer[index].valid) {
                 self.buffer[index].ref_count += 1;
                 return self.buffer[index].data.items;
             }
             return null;
        }

        fn is_index_in_range(self: Self, index: usize, start: usize, end: usize) bool {
            _ = self;
            if (start <= end) {
                return index >= start and index < end;
            } else {
                return index >= start or index < end;
            }
        }

        fn advance_head(self: *Self) void {
            if (self.head == self.flush_boundary and self.count > 0) {
                 self.flush_boundary = (self.flush_boundary + 1) % capacity;
            }
            self.head = (self.head + 1) % capacity;
        }

        fn advance_tail(self: *Self) void {
            self.tail = (self.tail + 1) % capacity;
        }

        fn save_to_disk(self: Self, val: []const T) void {
            std.debug.print("Saving to disk: {any}\n", .{val});
            _ = self;
        }
        
        pub fn submit_to_disk(self: *Self) void {
            self.flush_boundary = self.tail;
        }
        
        pub fn hot_count(self: Self) usize {
             if (self.tail >= self.flush_boundary) {
                return self.tail - self.flush_boundary;
            } else {
                return (capacity - self.flush_boundary) + self.tail;
            }
        }

        pub fn cold_count(self: Self) usize {
            return self.count - self.hot_count();
        }
    };
}

test "RingBuffer variable length records" {
    var rb = RingBuffer(i32, 10).init(std.testing.allocator);
    defer rb.deinit();

    // 1. Append (Start with 1 record)
    const idx1 = try rb.append(10);
    try std.testing.expectEqual(@as(usize, 1), rb.get(idx1).?.len);
    try std.testing.expectEqual(@as(i32, 10), rb.get(idx1).?[0]);

    // 2. Update (Add record)
    // Update idx1 with value 20. Should append.
    const idx1_new = try rb.update(idx1, 20);
    try std.testing.expectEqual(idx1, idx1_new); // Hot region, same index
    
    const items = rb.get(idx1).?;
    try std.testing.expectEqual(@as(usize, 2), items.len);
    try std.testing.expectEqual(@as(i32, 10), items[0]);
    try std.testing.expectEqual(@as(i32, 20), items[1]);
}

test "RingBuffer size limit eviction" {
    var rb = RingBuffer(i32, 5).init(std.testing.allocator);
    defer rb.deinit();

    // Append a node
    var idx = try rb.append(0);
    
    // Fill it up to 48
    var i: i32 = 1;
    while (i <= 48) : (i += 1) {
        idx = try rb.update(idx, i);
    }
    
    // Should still be valid (size 49 items: 0..48)
    // Wait, 0..48 is 49 items. MAX_SIZE=48.
    // Initial append(0) -> len=1.
    // Loop 1..48 (48 times) -> +48 items. Total 49.
    // The LAST update (i=48) should have triggered eviction.
    // Let's adjust to be precise.
    
    // Reset
    // We already triggered eviction if len > 48.
    // 0..47 is 48 items.
    // i=48 -> 49th item -> eviction.
    
    // Check if evicted
    // If evicted, get returns null
    try std.testing.expect(rb.get(idx) == null);
}

test "RingBuffer move cold to hot" {
    var rb = RingBuffer(i32, 5).init(std.testing.allocator);
    defer rb.deinit();
    
    const idx1 = try rb.append(1);
    rb.submit_to_disk(); // Make it cold
    
    // Update should move it
    const idx1_new = try rb.update(idx1, 2);
    
    try std.testing.expect(idx1 != idx1_new);
    try std.testing.expect(rb.get(idx1) == null); // Old invalid
    try std.testing.expect(rb.get(idx1_new) != null); // New valid
    try std.testing.expectEqual(@as(usize, 2), rb.get(idx1_new).?.len);
}

// Remove old tests that use incompatible types/logic
// Retaining "strict eviction" concept but adapting to new API
test "RingBuffer strict eviction with arrays" {
    var rb = RingBuffer(i32, 3).init(std.testing.allocator);
    defer rb.deinit();

    const idx1 = try rb.append(1);
    _ = try rb.append(2);
    _ = try rb.append(3);
    
    // Append 4. Buffer full. Evict idx1.
    const idx4 = try rb.append(4);
    
    // idx1 (index 0) is reused for idx4
    try std.testing.expectEqual(idx1, idx4);
    const items = rb.get(idx1).?;
    try std.testing.expectEqual(@as(usize, 1), items.len);
    try std.testing.expectEqual(@as(i32, 4), items[0]);
}

