const std = @import("std");

pub const Kind = enum {
    fleeting,
    literature,
    permanent,
    structure,
    daily,

    pub fn parse(value: []const u8) !Kind {
        return std.meta.stringToEnum(Kind, value) orelse error.InvalidNoteType;
    }

    /// Keep the prompts in headings so the note starts with an empty writing area.
    pub fn body(self: Kind) []const u8 {
        return switch (self) {
            .fleeting => "## Idea\n\n\n## Follow up\n\n",
            .literature => "## Source\n\n\n## Key points\n\n\n## My interpretation\n\n\n## Connections\n\n",
            .permanent => "## Claim\n\n\n## Reasoning\n\n\n## Evidence\n\n\n## Connections\n\n",
            .structure => "## Overview\n\n\n## Linked notes\n\n\n## Open questions\n\n",
            .daily => "## Priorities\n\n\n## Journal\n\n\n## Reflection\n\n",
        };
    }
};

test "each type has an editable template, unknown names fail" {
    inline for (std.meta.tags(Kind)) |kind| {
        try std.testing.expectEqual(kind, try Kind.parse(@tagName(kind)));
        try std.testing.expect(std.mem.startsWith(u8, kind.body(), "## "));
    }
    try std.testing.expectError(error.InvalidNoteType, Kind.parse("unknown"));
}
