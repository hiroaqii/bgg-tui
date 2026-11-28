//! Short-lived XML tree. zig-xml validates the document and expands XML references.
//! Endpoint decoders copy only their public fields into the response arena.
const std = @import("std");
const xml = @import("xml");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;

pub const max_bytes = 16 * 1024 * 1024;
const max_depth = 32;
const max_nodes = 256 * 1024;
const Attribute = struct { name: []const u8, value: []const u8 };

pub const Element = struct {
    name: []const u8 = "",
    attrs: []const Attribute = &.{},
    content: []const u8 = "",
    first: ?*Element = null,
    next: ?*Element = null,

    pub fn children(self: *const Element, name: []const u8) Children {
        return .{ .cursor = self.first, .name = name };
    }

    pub fn child(self: *const Element, name: []const u8) *const Element {
        var it = self.children(name);
        return it.next() orelse &.{};
    }

    pub fn attr(self: *const Element, name: []const u8) []const u8 {
        for (self.attrs) |field| {
            if (eql(u8, field.name, name)) return field.value;
        }
        return "";
    }

    pub fn id(self: *const Element, name: []const u8) !u32 {
        const identifier = number(self.attr(name));
        return if (identifier == 0) error.InvalidResponse else identifier;
    }

    pub fn value(self: *const Element) []const u8 {
        const field = self.attr("value");
        return if (field.len == 0) self.content else field;
    }

    pub fn named(self: *const Element, tag: []const u8, key: []const u8, value_name: []const u8) *const Element {
        var it = self.children(tag);
        while (it.next()) |el| {
            if (eql(u8, el.attr(key), value_name)) return el;
        }
        return &.{};
    }
};

const Children = struct {
    cursor: ?*const Element,
    name: []const u8,

    pub fn next(self: *Children) ?*const Element {
        while (self.cursor) |current| {
            self.cursor = current.next;
            if (eql(u8, current.name, self.name)) return current;
        }
        return null;
    }
};

pub fn number(text: []const u8) u32 {
    return std.fmt.parseInt(u32, text, 10) catch 0;
}
pub fn decimal(text: []const u8) f64 {
    const value = std.fmt.parseFloat(f64, text) catch return 0;
    return if (std.math.isFinite(value)) value else 0;
}

pub fn parse(scratch: Allocator, bytes: []const u8) !*const Element {
    if (bytes.len > max_bytes) return error.ResponseTooLarge;
    var source = xml.Reader.Static.init(scratch, bytes, .{ .updateLocation = null, .namespace_aware = false });
    defer source.deinit();
    const reader = &source.interface;
    try reader.skipProlog();
    var count: usize = 0;
    const root = try readElement(scratch, reader, 1, &count);
    // Validate all trailing input too, including an unexpected second root.
    while (try reader.read() != .eof) {}
    return root;
}

fn readElement(a: Allocator, reader: *xml.Reader, depth: usize, count: *usize) anyerror!*Element {
    if (depth > max_depth or count.* == max_nodes or reader.attributeCount() > 64) return error.ResponseTooLarge;
    count.* += 1;
    const el = try a.create(Element);
    const fields = try a.alloc(Attribute, reader.attributeCount());
    for (fields, 0..) |*field, i| field.* = .{
        .name = try a.dupe(u8, reader.attributeName(i)),
        .value = try reader.attributeValueAlloc(a, i),
    };
    el.* = .{ .name = try a.dupe(u8, reader.elementName()), .attrs = fields };
    var tail = &el.first;
    var chars: std.ArrayList(u8) = .empty;
    while (true) {
        switch (try reader.read()) {
            .element_end => break,
            .element_start => {
                const child = try readElement(a, reader, depth + 1, count);
                tail.* = child;
                tail = &child.next;
            },
            .text => try chars.appendSlice(a, try reader.text()),
            .cdata => try chars.appendSlice(a, try reader.cdata()),
            .entity_reference => try chars.appendSlice(a, xml.predefined_entities.get(reader.entityReferenceName()) orelse return error.MalformedXml),
            .character_reference => {
                var buffer: [4]u8 = undefined;
                const len = try std.unicode.utf8Encode(reader.characterReferenceChar(), &buffer);
                try chars.appendSlice(a, buffer[0..len]);
            },
            .comment, .pi => {},
            .eof, .xml_declaration => return error.MalformedXml,
        }
    }
    el.content = std.mem.trim(u8, chars.items, " \t\r\n");
    return el;
}
