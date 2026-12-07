//! Documentation builder and doctest extractor for `zig-high`.
//!
//! Commands:
//!   docgen build <guide_md> <src_dir> <out_dir>   -> Emits `index.html`, `api.md`, and `guide.md`
//!   docgen doctest <guide_md> <out_zig> [--ext]   -> Extracts runnable Zig `test` blocks

const std = @import("std");
const zhigh = @import("zhigh");

const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;

const ModuleDesc = struct {
    name: []const u8,
    summary_file: []const u8,
    files: []const []const u8,
};

const module_descs = [_]ModuleDesc{
    .{ .name = "zhigh", .summary_file = "root.zig", .files = &.{ "root.zig", "prelude.zig", "print.zig" } },
    .{ .name = "zhigh.config", .summary_file = "config/root.zig", .files = &.{"config/root.zig"} },
    .{ .name = "zhigh.runtime", .summary_file = "runtime/root.zig", .files = &.{"runtime/root.zig"} },
    .{ .name = "zhigh.mem", .summary_file = "mem/root.zig", .files = &.{ "mem/root.zig", "mem/arc.zig", "mem/arena.zig" } },
    .{ .name = "zhigh.str", .summary_file = "str/root.zig", .files = &.{"str/root.zig"} },
    .{ .name = "zhigh.regex", .summary_file = "regex/root.zig", .files = &.{"regex/root.zig"} },
    .{ .name = "zhigh.func", .summary_file = "func/root.zig", .files = &.{ "func/root.zig", "func/op.zig" } },
    .{ .name = "zhigh.collections", .summary_file = "collections/root.zig", .files = &.{ "collections/list.zig", "collections/map.zig", "collections/set.zig", "collections/seq.zig" } },
    .{ .name = "zhigh.dod", .summary_file = "dod/root.zig", .files = &.{ "dod/table.zig", "dod/pool.zig", "dod/intern.zig" } },
    .{ .name = "zhigh.sync", .summary_file = "sync/root.zig", .files = &.{ "sync/root.zig", "sync/chan.zig", "sync/go.zig", "sync/promise.zig" } },
    .{ .name = "zhigh.coro", .summary_file = "coro/root.zig", .files = &.{ "coro/generator.zig", "coro/scheduler.zig", "coro/sync.zig" } },
    .{ .name = "zhigh.errors", .summary_file = "errors/root.zig", .files = &.{"errors/root.zig"} },
    .{ .name = "zhigh.time", .summary_file = "time/root.zig", .files = &.{"time/root.zig"} },
    .{ .name = "zhigh.json", .summary_file = "json/root.zig", .files = &.{ "json/root.zig", "json/value.zig" } },
    .{ .name = "zhigh.fs", .summary_file = "fs/root.zig", .files = &.{ "fs/root.zig", "fs/path.zig", "fs/proc.zig" } },
    .{ .name = "zhigh.cli", .summary_file = "cli/root.zig", .files = &.{ "cli/root.zig", "cli/env.zig" } },
    .{ .name = "zhigh.http", .summary_file = "http/root.zig", .files = &.{ "http/root.zig", "http/router.zig", "http/server.zig", "http/client.zig" } },
};

const DeclEntry = struct {
    name: []const u8,
    signature: []const u8,
    doc: []const u8,
    source_file: []const u8,
};

const ModuleDoc = struct {
    name: []const u8,
    slug: []const u8,
    summary: []const u8,
    decls: []const DeclEntry,
};

const TocEntry = struct {
    level: u8,
    title: []const u8,
    slug: []const u8,
};

pub fn main(init: std.process.Init) !void {
    zhigh.runtime.init(init);
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len < 2) return error.InvalidArguments;

    if (std.mem.eql(u8, args[1], "build")) {
        if (args.len != 5) return error.ExpectedBuildArgs;
        try runBuild(alloc, init.io, args[2], args[3], args[4]);
    } else if (std.mem.eql(u8, args[1], "doctest")) {
        if (args.len < 4 or args.len > 5) return error.ExpectedDoctestArgs;
        const include_ext = args.len == 5 and std.mem.eql(u8, args[4], "--ext");
        try runDoctest(alloc, init.io, args[2], args[3], include_ext);
    } else {
        return error.UnknownSubcommand;
    }
}

fn runDoctest(alloc: Allocator, io: std.Io, guide_path: []const u8, out_zig_path: []const u8, include_ext: bool) !void {
    const md_raw = try std.Io.Dir.cwd().readFileAlloc(io, guide_path, alloc, .unlimited);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(alloc,
        \\//! Auto-generated doctests extracted from docs/guide.md by tools/docgen.zig.
        \\const std = @import("std");
        \\const zhigh = @import("zhigh");
        \\
        \\
    );

    var section: []const u8 = "guide";
    var marker: ?enum { stock, ext } = null;
    var count: usize = 0;

    var line_it = splitLines(md_raw);
    var line_no: usize = 0;
    while (line_it.next()) |raw_line| {
        line_no += 1;
        const trimmed = std.mem.trim(u8, raw_line, " \t\r");

        if (std.mem.startsWith(u8, trimmed, "## ")) {
            section = std.mem.trim(u8, trimmed[3..], " \t");
            marker = null;
            continue;
        }
        if (std.mem.eql(u8, trimmed, "<!-- doctest -->")) {
            marker = .stock;
            continue;
        }
        if (std.mem.eql(u8, trimmed, "<!-- doctest:ext -->")) {
            marker = .ext;
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "```zig")) {
            const kind = marker;
            marker = null;
            var code: std.ArrayList(u8) = .empty;
            while (line_it.next()) |code_line| {
                line_no += 1;
                const code_trimmed = std.mem.trimEnd(u8, code_line, " \t\r");
                if (std.mem.eql(u8, code_trimmed, "```")) break;
                try code.appendSlice(alloc, std.mem.trimEnd(u8, code_line, "\r"));
                try code.append(alloc, '\n');
            }
            if (kind) |k| {
                if (k == .stock or (k == .ext and include_ext)) {
                    count += 1;
                    const header = try std.fmt.allocPrint(alloc, "test \"docs/guide.md:{d} {s}\" {{\n", .{ line_no, section });
                    try out.appendSlice(alloc, header);
                    try appendIndented(alloc, &out, code.items);
                    try out.appendSlice(alloc, "}\n\n");
                }
            }
            continue;
        }

        if (trimmed.len != 0) marker = null;
    }

    if (count == 0) return error.NoDoctestsFound;
    try writeFileCreatingParent(io, out_zig_path, out.items);
}

fn runBuild(alloc: Allocator, io: std.Io, guide_path: []const u8, src_dir: []const u8, out_dir: []const u8) !void {
    const guide_md = try std.Io.Dir.cwd().readFileAlloc(io, guide_path, alloc, .unlimited);

    var modules: std.ArrayList(ModuleDoc) = .empty;
    for (module_descs) |desc| {
        if (try extractModuleDoc(alloc, io, src_dir, desc)) |mdoc| {
            try modules.append(alloc, mdoc);
        }
    }

    var guide_html: std.ArrayList(u8) = .empty;
    var guide_toc: std.ArrayList(TocEntry) = .empty;
    try renderMarkdown(alloc, guide_md, &guide_html, &guide_toc);

    const api_md = try renderApiMarkdown(alloc, modules.items);
    const index_html = try renderFullHtml(alloc, guide_html.items, guide_toc.items, modules.items);

    try std.Io.Dir.cwd().createDirPath(io, out_dir);
    try writeFileCreatingParent(io, try std.fs.path.join(alloc, &.{ out_dir, "guide.md" }), guide_md);
    try writeFileCreatingParent(io, try std.fs.path.join(alloc, &.{ out_dir, "api.md" }), api_md);
    try writeFileCreatingParent(io, try std.fs.path.join(alloc, &.{ out_dir, "index.html" }), index_html);
}

fn writeFileCreatingParent(io: std.Io, file_path: []const u8, contents: []const u8) !void {
    if (std.fs.path.dirname(file_path)) |parent| {
        if (parent.len > 0) try std.Io.Dir.cwd().createDirPath(io, parent);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = contents });
}

fn appendIndented(alloc: Allocator, out: *std.ArrayList(u8), code: []const u8) !void {
    var it = splitLines(code);
    while (it.next()) |line| {
        if (line.len > 0) {
            try out.appendSlice(alloc, "    ");
            try out.appendSlice(alloc, line);
        }
        try out.append(alloc, '\n');
    }
}

fn splitLines(text: []const u8) std.mem.SplitIterator(u8, .scalar) {
    return std.mem.splitScalar(u8, text, '\n');
}

fn extractModuleDoc(alloc: Allocator, io: std.Io, src_dir: []const u8, desc: ModuleDesc) !?ModuleDoc {
    const summary_path = try std.fs.path.join(alloc, &.{ src_dir, desc.summary_file });
    const summary_src = std.Io.Dir.cwd().readFileAlloc(io, summary_path, alloc, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    const summary = try extractContainerDoc(alloc, summary_src);

    var decls: std.ArrayList(DeclEntry) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;

    for (desc.files) |rel_file| {
        const full_path = try std.fs.path.join(alloc, &.{ src_dir, rel_file });
        const raw = std.Io.Dir.cwd().readFileAlloc(io, full_path, alloc, .unlimited) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        const source_z = try dupeZ(alloc, raw);
        var tree = try Ast.parse(alloc, source_z, .{});
        defer tree.deinit(alloc);

        for (tree.rootDecls()) |decl| {
            try collectDeclFromNode(alloc, &tree, decl, "", rel_file, &decls, &seen, true);
        }
    }

    return .{
        .name = desc.name,
        .slug = try slugify(alloc, desc.name),
        .summary = summary,
        .decls = decls.items,
    };
}

fn collectDeclFromNode(
    alloc: Allocator,
    tree: *const Ast,
    decl: Ast.Node.Index,
    prefix: []const u8,
    rel_file: []const u8,
    decls: *std.ArrayList(DeclEntry),
    seen: *std.StringHashMapUnmanaged(void),
    recurse_containers: bool,
) !void {
    const first_tok = tree.firstToken(decl);
    if (!isPubDecl(tree, decl, first_tok)) return;

    var name_buf: []const u8 = "";
    var raw_header: []const u8 = "";
    var recurse_node: ?Ast.Node.Index = null;

    var fn_buf: [1]Ast.Node.Index = undefined;
    switch (tree.nodeTag(decl)) {
        .fn_decl => {
            const proto_node, const body_node = tree.nodeData(decl).node_and_node;
            const fp = tree.fullFnProto(&fn_buf, proto_node) orelse return;
            const name_tok = fp.name_token orelse return;
            name_buf = tree.tokenSlice(name_tok);
            raw_header = sliceTokenSpan(tree, first_tok, tree.lastToken(proto_node));
            if (recurse_containers) recurse_node = findReturnedContainer(tree, body_node);
        },
        .fn_proto, .fn_proto_multi, .fn_proto_one, .fn_proto_simple => {
            const fp = tree.fullFnProto(&fn_buf, decl) orelse return;
            const name_tok = fp.name_token orelse return;
            name_buf = tree.tokenSlice(name_tok);
            raw_header = sliceTokenSpan(tree, first_tok, tree.lastToken(decl));
        },
        .simple_var_decl, .local_var_decl, .global_var_decl, .aligned_var_decl => {
            const vd = tree.fullVarDecl(decl) orelse return;
            const name_tok = vd.ast.mut_token + 1;
            if (tree.tokenTag(name_tok) != .identifier) return;
            name_buf = tree.tokenSlice(name_tok);
            const init_node = vd.ast.init_node.unwrap();
            raw_header = summarizeVarDeclHeader(tree, first_tok, name_tok, vd.ast.type_node.unwrap(), init_node);
            if (recurse_containers) {
                if (init_node) |inode| {
                    if (isContainerNode(tree, inode)) recurse_node = inode;
                }
            }
        },
        else => return,
    }

    if (name_buf.len == 0) return;
    if (std.mem.startsWith(u8, name_buf, "__zhigh_") or std.mem.eql(u8, name_buf, "zhigh") or std.mem.eql(u8, name_buf, "zigh") or std.mem.eql(u8, name_buf, "std")) return;

    const qualified = if (prefix.len == 0)
        name_buf
    else
        try std.fmt.allocPrint(alloc, "{s}.{s}", .{ prefix, name_buf });

    if (!seen.contains(qualified)) {
        try seen.put(alloc, qualified, {});
        const clean_sig = try collapseWhitespace(alloc, raw_header);
        const doc = try extractPrecedingDoc(alloc, tree, first_tok);
        try decls.append(alloc, .{
            .name = qualified,
            .signature = clean_sig,
            .doc = doc,
            .source_file = rel_file,
        });
    }

    if (recurse_node) |cnode| {
        var mbuf: [2]Ast.Node.Index = undefined;
        if (tree.fullContainerDecl(&mbuf, cnode)) |cd| {
            for (cd.ast.members) |member| {
                try collectDeclFromNode(alloc, tree, member, qualified, rel_file, decls, seen, false);
            }
        }
    }
}

fn isPubDecl(tree: *const Ast, decl: Ast.Node.Index, first_tok: Ast.TokenIndex) bool {
    const main_tok = tree.nodeMainToken(decl);
    var tok = first_tok;
    while (tok <= main_tok and tok < tree.tokens.len) : (tok += 1) {
        if (tree.tokenTag(tok) == .keyword_pub) return true;
        if (tok == main_tok) break;
    }
    return false;
}

fn isContainerNode(tree: *const Ast, node: Ast.Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .container_decl, .container_decl_trailing, .container_decl_two, .container_decl_two_trailing, .container_decl_arg, .container_decl_arg_trailing => true,
        else => false,
    };
}

fn findReturnedContainer(tree: *const Ast, body_node: Ast.Node.Index) ?Ast.Node.Index {
    var stmt_buf: [2]Ast.Node.Index = undefined;
    const stmts = tree.blockStatements(&stmt_buf, body_node) orelse return null;
    for (stmts) |stmt| {
        if (tree.nodeTag(stmt) == .@"return") {
            if (tree.nodeData(stmt).opt_node.unwrap()) |ret_val| {
                if (isContainerNode(tree, ret_val)) return ret_val;
            }
        }
    }
    return null;
}

fn summarizeVarDeclHeader(
    tree: *const Ast,
    first_tok: Ast.TokenIndex,
    name_tok: Ast.TokenIndex,
    type_node: ?Ast.Node.Index,
    init_node: ?Ast.Node.Index,
) []const u8 {
    if (init_node) |inode| {
        const itag = tree.nodeTag(inode);
        if (isContainerNode(tree, inode) or itag == .@"if" or itag == .if_simple) {
            const end_tok = if (type_node) |tn| tree.lastToken(tn) else name_tok;
            return sliceTokenSpan(tree, first_tok, end_tok);
        }
        const rhs_src = sliceTokenSpan(tree, tree.firstToken(inode), tree.lastToken(inode));
        if (rhs_src.len <= 64 and std.mem.indexOfScalar(u8, rhs_src, '\n') == null) {
            return sliceTokenSpan(tree, first_tok, tree.lastToken(inode));
        }
    }
    const end_tok = if (type_node) |tn| tree.lastToken(tn) else name_tok;
    return sliceTokenSpan(tree, first_tok, end_tok);
}

fn sliceTokenSpan(tree: *const Ast, start_tok: Ast.TokenIndex, end_tok: Ast.TokenIndex) []const u8 {
    const start_off = tree.tokenStart(start_tok);
    const last_off = tree.tokenStart(end_tok);
    const last_slice = tree.tokenSlice(end_tok);
    const end_off = last_off + last_slice.len;
    if (start_off >= end_off or end_off > tree.source.len) return "";
    return tree.source[start_off..end_off];
}

fn extractContainerDoc(alloc: Allocator, source: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = splitLines(source);
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, "//!")) break;
        const text = std.mem.trimStart(u8, trimmed[3..], " ");
        if (out.items.len > 0) try out.append(alloc, '\n');
        try out.appendSlice(alloc, text);
    }
    return out.items;
}

fn extractPrecedingDoc(alloc: Allocator, tree: *const Ast, decl_tok: Ast.TokenIndex) ![]const u8 {
    if (decl_tok == 0) return "";
    const decl_start = tree.tokenStart(decl_tok);
    const prefix_src = tree.source[0..decl_start];

    var lines_rev: std.ArrayList([]const u8) = .empty;
    var end: usize = prefix_src.len;
    // Skip trailing horizontal whitespace before decl_tok, up to one newline.
    while (end > 0 and (prefix_src[end - 1] == ' ' or prefix_src[end - 1] == '\t' or prefix_src[end - 1] == '\r')) {
        end -= 1;
    }
    if (end > 0 and prefix_src[end - 1] == '\n') end -= 1;

    while (end > 0) {
        const line_start = if (std.mem.lastIndexOfScalar(u8, prefix_src[0..end], '\n')) |nl| nl + 1 else 0;
        const line = std.mem.trim(u8, prefix_src[line_start..end], " \t\r");
        if (!std.mem.startsWith(u8, line, "///")) break;
        try lines_rev.append(alloc, std.mem.trimStart(u8, line[3..], " "));
        if (line_start == 0) break;
        end = line_start - 1;
    }
    if (lines_rev.items.len == 0) return "";

    var out: std.ArrayList(u8) = .empty;
    var i = lines_rev.items.len;
    while (i > 0) {
        i -= 1;
        if (out.items.len > 0) try out.append(alloc, ' ');
        try out.appendSlice(alloc, lines_rev.items[i]);
    }
    return out.items;
}

fn collapseWhitespace(alloc: Allocator, raw: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var in_ws = false;
    for (raw) |c| {
        if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
            if (!in_ws and out.items.len > 0) {
                try out.append(alloc, ' ');
                in_ws = true;
            }
        } else {
            try out.append(alloc, c);
            in_ws = false;
        }
    }
    return std.mem.trim(u8, out.items, " ");
}

fn slugify(alloc: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var prev_dash = false;
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(alloc, std.ascii.toLower(c));
            prev_dash = false;
        } else if (!prev_dash and out.items.len > 0) {
            try out.append(alloc, '-');
            prev_dash = true;
        }
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') {
        _ = out.pop();
    }
    return out.items;
}

fn renderApiMarkdown(alloc: Allocator, modules: []const ModuleDoc) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(alloc, "# zig-high (`zhigh`) API Reference\n\n");
    try out.appendSlice(alloc, "Generated directly from `src/` declarations via `zig build docs`.\n\n");

    for (modules) |mod| {
        try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "## `{s}`\n\n", .{mod.name}));
        if (mod.summary.len > 0) {
            try out.appendSlice(alloc, mod.summary);
            try out.appendSlice(alloc, "\n\n");
        }
        if (mod.decls.len == 0) continue;
        try out.appendSlice(alloc, "| Symbol | Signature | Description |\n| :--- | :--- | :--- |\n");
        for (mod.decls) |d| {
            const doc_cell = if (d.doc.len > 0) d.doc else "—";
            try out.appendSlice(alloc, "| `");
            try appendMdTableEscaped(alloc, &out, d.name);
            try out.appendSlice(alloc, "` | `");
            try appendMdTableEscaped(alloc, &out, d.signature);
            try out.appendSlice(alloc, "` | ");
            try appendMdTableEscaped(alloc, &out, doc_cell);
            try out.appendSlice(alloc, " |\n");
        }
        try out.append(alloc, '\n');
    }
    return out.items;
}

fn appendMdTableEscaped(alloc: Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| {
        if (c == '|') {
            try out.appendSlice(alloc, "\\|");
        } else {
            try out.append(alloc, c);
        }
    }
}

fn renderMarkdown(alloc: Allocator, md: []const u8, out: *std.ArrayList(u8), toc: *std.ArrayList(TocEntry)) !void {
    var lines: std.ArrayList([]const u8) = .empty;
    var split = splitLines(md);
    while (split.next()) |raw_line| {
        try lines.append(alloc, std.mem.trimEnd(u8, raw_line, "\r"));
    }

    var in_ul = false;
    const closeLists = struct {
        fn run(a: Allocator, buf: *std.ArrayList(u8), ul: *bool) !void {
            if (ul.*) {
                try buf.appendSlice(a, "</ul>\n");
                ul.* = false;
            }
        }
    }.run;

    var idx: usize = 0;
    while (idx < lines.items.len) {
        const trimmed = std.mem.trim(u8, lines.items[idx], " \t");

        if (std.mem.eql(u8, trimmed, "<!-- doctest -->") or std.mem.eql(u8, trimmed, "<!-- doctest:ext -->")) {
            idx += 1;
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "```")) {
            try closeLists(alloc, out, &in_ul);
            const lang = std.mem.trim(u8, trimmed[3..], " \t");
            idx += 1;
            var code: std.ArrayList(u8) = .empty;
            while (idx < lines.items.len) : (idx += 1) {
                const c_trim = std.mem.trim(u8, lines.items[idx], " \t");
                if (std.mem.eql(u8, c_trim, "```")) {
                    idx += 1;
                    break;
                }
                try code.appendSlice(alloc, lines.items[idx]);
                try code.append(alloc, '\n');
            }
            try out.appendSlice(alloc, "<div class=\"code-wrap\"><button class=\"copy-btn\" type=\"button\">Copy</button><pre><code class=\"lang-");
            try appendHtmlEscaped(alloc, out, if (lang.len > 0) lang else "text");
            try out.appendSlice(alloc, "\">");
            if (std.mem.eql(u8, lang, "zig")) {
                try highlightZig(alloc, out, code.items);
            } else {
                try appendHtmlEscaped(alloc, out, code.items);
            }
            try out.appendSlice(alloc, "</code></pre></div>\n");
            continue;
        }

        if (trimmed.len == 0) {
            try closeLists(alloc, out, &in_ul);
            idx += 1;
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "### ") or std.mem.startsWith(u8, trimmed, "## ") or std.mem.startsWith(u8, trimmed, "# ")) {
            try closeLists(alloc, out, &in_ul);
            const lvl: u8 = if (std.mem.startsWith(u8, trimmed, "### ")) 3 else if (std.mem.startsWith(u8, trimmed, "## ")) 2 else 1;
            const title = std.mem.trim(u8, trimmed[lvl + 1 ..], " \t");
            const slug = try slugify(alloc, title);
            if (lvl >= 2) try toc.append(alloc, .{ .level = lvl, .title = title, .slug = slug });
            try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "<h{d} id=\"{s}\">", .{ lvl, slug }));
            try appendInlineMarkdown(alloc, out, title);
            try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "</h{d}>\n", .{lvl}));
            idx += 1;
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "|")) {
            try closeLists(alloc, out, &in_ul);
            var rows: std.ArrayList([]const u8) = .empty;
            while (idx < lines.items.len) {
                const ttrim = std.mem.trim(u8, lines.items[idx], " \t");
                if (!std.mem.startsWith(u8, ttrim, "|")) break;
                try rows.append(alloc, ttrim);
                idx += 1;
            }
            try renderTable(alloc, out, rows.items);
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "- ")) {
            if (!in_ul) {
                try out.appendSlice(alloc, "<ul>\n");
                in_ul = true;
            }
            try out.appendSlice(alloc, "<li>");
            try appendInlineMarkdown(alloc, out, trimmed[2..]);
            try out.appendSlice(alloc, "</li>\n");
            idx += 1;
            continue;
        }

        try closeLists(alloc, out, &in_ul);
        try out.appendSlice(alloc, "<p>");
        try appendInlineMarkdown(alloc, out, trimmed);
        try out.appendSlice(alloc, "</p>\n");
        idx += 1;
    }
    try closeLists(alloc, out, &in_ul);
}

fn renderTable(alloc: Allocator, out: *std.ArrayList(u8), rows: []const []const u8) !void {
    try out.appendSlice(alloc, "<table>\n");
    for (rows, 0..) |row, idx| {
        if (idx == 1 and isTableSepRow(row)) continue;
        const tag = if (idx == 0) "th" else "td";
        if (idx == 0) try out.appendSlice(alloc, "<thead>\n") else if (idx == 2) try out.appendSlice(alloc, "<tbody>\n");
        try out.appendSlice(alloc, "<tr>");
        const inner = std.mem.trim(u8, row, "|");
        var cell_it = std.mem.splitScalar(u8, inner, '|');
        while (cell_it.next()) |cell_raw| {
            const cell = std.mem.trim(u8, cell_raw, " \t");
            try out.appendSlice(alloc, "<");
            try out.appendSlice(alloc, tag);
            try out.appendSlice(alloc, ">");
            try appendInlineMarkdown(alloc, out, cell);
            try out.appendSlice(alloc, "</");
            try out.appendSlice(alloc, tag);
            try out.appendSlice(alloc, ">");
        }
        try out.appendSlice(alloc, "</tr>\n");
        if (idx == 0) try out.appendSlice(alloc, "</thead>\n");
    }
    if (rows.len > 2) try out.appendSlice(alloc, "</tbody>\n");
    try out.appendSlice(alloc, "</table>\n");
}

fn isTableSepRow(row: []const u8) bool {
    for (row) |c| {
        if (c != '|' and c != '-' and c != ':' and c != ' ') return false;
    }
    return true;
}

fn appendInlineMarkdown(alloc: Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '`') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '`')) |end| {
                try out.appendSlice(alloc, "<code>");
                try appendHtmlEscaped(alloc, out, text[i + 1 .. end]);
                try out.appendSlice(alloc, "</code>");
                i = end + 1;
                continue;
            }
        }
        if (i + 1 < text.len and text[i] == '*' and text[i + 1] == '*') {
            if (std.mem.indexOfPos(u8, text, i + 2, "**")) |end| {
                try out.appendSlice(alloc, "<strong>");
                try appendHtmlEscaped(alloc, out, text[i + 2 .. end]);
                try out.appendSlice(alloc, "</strong>");
                i = end + 2;
                continue;
            }
        }
        try appendHtmlChar(alloc, out, text[i]);
        i += 1;
    }
}

fn dupeZ(alloc: Allocator, s: []const u8) ![:0]u8 {
    const buf = try alloc.allocSentinel(u8, s.len, 0);
    @memcpy(buf, s);
    return buf;
}

fn highlightZig(alloc: Allocator, out: *std.ArrayList(u8), code: []const u8) !void {
    const code_z = try dupeZ(alloc, code);
    var tok = std.zig.Tokenizer.init(code_z);
    var cursor: usize = 0;
    while (true) {
        const t = tok.next();
        if (t.tag == .eof) break;
        if (t.loc.start > cursor) {
            try appendHighlightedGap(alloc, out, code_z[cursor..t.loc.start]);
        }
        const lexeme = code_z[t.loc.start..t.loc.end];
        const cls: ?[]const u8 = switch (t.tag) {
            .keyword_const,
            .keyword_var,
            .keyword_fn,
            .keyword_pub,
            .keyword_struct,
            .keyword_enum,
            .keyword_union,
            .keyword_if,
            .keyword_else,
            .keyword_for,
            .keyword_while,
            .keyword_switch,
            .keyword_return,
            .keyword_try,
            .keyword_catch,
            .keyword_orelse,
            .keyword_defer,
            .keyword_errdefer,
            .keyword_comptime,
            .keyword_inline,
            .keyword_error,
            .keyword_and,
            .keyword_or,
            .keyword_break,
            .keyword_continue,
            => "kw",
            .builtin => "bi",
            .string_literal, .multiline_string_literal_line, .char_literal => "st",
            .number_literal => "nu",
            .doc_comment, .container_doc_comment => "cm",
            else => null,
        };
        if (cls) |c| {
            try out.appendSlice(alloc, "<span class=\"");
            try out.appendSlice(alloc, c);
            try out.appendSlice(alloc, "\">");
            try appendHtmlEscaped(alloc, out, lexeme);
            try out.appendSlice(alloc, "</span>");
        } else {
            try appendHtmlEscaped(alloc, out, lexeme);
        }
        cursor = t.loc.end;
    }
    if (cursor < code.len) try appendHighlightedGap(alloc, out, code[cursor..]);
}

fn appendHighlightedGap(alloc: Allocator, out: *std.ArrayList(u8), gap: []const u8) !void {
    var i: usize = 0;
    while (i < gap.len) {
        if (i + 1 < gap.len and gap[i] == '/' and gap[i + 1] == '/') {
            const end = std.mem.indexOfScalarPos(u8, gap, i, '\n') orelse gap.len;
            try out.appendSlice(alloc, "<span class=\"cm\">");
            try appendHtmlEscaped(alloc, out, gap[i..end]);
            try out.appendSlice(alloc, "</span>");
            i = end;
        } else {
            try appendHtmlChar(alloc, out, gap[i]);
            i += 1;
        }
    }
}

fn appendHtmlEscaped(alloc: Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| try appendHtmlChar(alloc, out, c);
}

fn appendHtmlChar(alloc: Allocator, out: *std.ArrayList(u8), c: u8) !void {
    switch (c) {
        '&' => try out.appendSlice(alloc, "&amp;"),
        '<' => try out.appendSlice(alloc, "&lt;"),
        '>' => try out.appendSlice(alloc, "&gt;"),
        '"' => try out.appendSlice(alloc, "&quot;"),
        else => try out.append(alloc, c),
    }
}

fn renderFullHtml(
    alloc: Allocator,
    guide_html: []const u8,
    toc: []const TocEntry,
    modules: []const ModuleDoc,
) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(alloc, html_head);

    try out.appendSlice(alloc, "<aside class=\"sidebar\">\n<div class=\"brand\">zig-high <span>v0.17</span></div>\n");
    try out.appendSlice(alloc, "<input id=\"search\" type=\"search\" placeholder=\"Filter guide &amp; API (/)...\" autocomplete=\"off\">\n");
    try out.appendSlice(alloc, "<div class=\"nav-group\">Guide</div>\n<nav id=\"nav-guide\">\n");
    for (toc) |entry| {
        const cls = if (entry.level == 2) "nav-h2" else "nav-h3";
        try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "<a class=\"{s}\" href=\"#{s}\">", .{ cls, entry.slug }));
        try appendHtmlEscaped(alloc, &out, entry.title);
        try out.appendSlice(alloc, "</a>\n");
    }
    try out.appendSlice(alloc, "</nav>\n<div class=\"nav-group\">API Reference</div>\n<nav id=\"nav-api\">\n");
    for (modules) |mod| {
        try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "<a class=\"nav-h2\" href=\"#mod-{s}\">", .{mod.slug}));
        try appendHtmlEscaped(alloc, &out, mod.name);
        try out.appendSlice(alloc, "</a>\n");
    }
    try out.appendSlice(alloc, "</nav>\n</aside>\n<main class=\"content\">\n<section id=\"guide-section\">\n");
    try out.appendSlice(alloc, guide_html);
    try out.appendSlice(alloc, "</section>\n<section id=\"api-section\">\n<h2 id=\"api-reference\">Module API Reference</h2>\n");
    for (modules) |mod| {
        try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "<div class=\"api-card\" id=\"mod-{s}\" data-filter=\"{s}\">\n<h3><code>", .{ mod.slug, mod.name }));
        try appendHtmlEscaped(alloc, &out, mod.name);
        try out.appendSlice(alloc, "</code></h3>\n");
        if (mod.summary.len > 0) {
            try out.appendSlice(alloc, "<p class=\"summary\">");
            try appendInlineMarkdown(alloc, &out, mod.summary);
            try out.appendSlice(alloc, "</p>\n");
        }
        if (mod.decls.len > 0) {
            try out.appendSlice(alloc, "<table><thead><tr><th>Symbol</th><th>Signature</th><th>Doc</th></tr></thead><tbody>\n");
            for (mod.decls) |d| {
                try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "<tr class=\"api-row\" data-filter=\"{s} {s}\"><td><code>", .{ mod.name, d.name }));
                try appendHtmlEscaped(alloc, &out, d.name);
                try out.appendSlice(alloc, "</code></td><td><code>");
                try appendHtmlEscaped(alloc, &out, d.signature);
                try out.appendSlice(alloc, "</code></td><td>");
                try appendInlineMarkdown(alloc, &out, d.doc);
                try out.appendSlice(alloc, "</td></tr>\n");
            }
            try out.appendSlice(alloc, "</tbody></table>\n");
        }
        try out.appendSlice(alloc, "</div>\n");
    }
    try out.appendSlice(alloc, "</section>\n</main>\n");
    try out.appendSlice(alloc, html_tail);
    return out.items;
}

const html_head =
    \\<!doctype html>
    \\<html lang="en">
    \\<head>
    \\<meta charset="utf-8">
    \\<meta name="viewport" content="width=device-width, initial-scale=1">
    \\<title>zig-high (zhigh) Documentation</title>
    \\<style>
    \\:root{--bg:#ffffff;--fg:#1f2328;--muted:#59636e;--border:#d0d7de;--card:#f6f8fa;--code-bg:#f3f5f7;--accent:#0969da;--kw:#cf222e;--bi:#8250df;--st:#0a3069;--nu:#0550ae;--cm:#6e7781}
    \\@media(prefers-color-scheme:dark){:root{--bg:#0d1117;--fg:#e6edf3;--muted:#8b949e;--border:#30363d;--card:#161b22;--code-bg:#161b22;--accent:#58a6ff;--kw:#ff7b72;--bi:#d2a8ff;--st:#a5d6ff;--nu:#79c0ff;--cm:#8b949e}}
    \\*{box-sizing:border-box}body{margin:0;display:flex;min-height:100vh;background:var(--bg);color:var(--fg);font:15px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
    \\.sidebar{width:270px;flex-shrink:0;border-right:1px solid var(--border);background:var(--card);padding:16px;position:sticky;top:0;height:100vh;overflow-y:auto}
    \\.brand{font-weight:700;font-size:18px;margin-bottom:10px}.brand span{font-size:12px;color:var(--accent);font-weight:600}
    \\#search{width:100%;padding:7px 10px;border:1px solid var(--border);border-radius:6px;background:var(--bg);color:var(--fg);margin-bottom:14px;font-size:13px}
    \\.nav-group{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted);margin:14px 0 6px;font-weight:600}
    \\nav a{display:block;padding:4px 8px;border-radius:5px;color:var(--fg);text-decoration:none;font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    \\nav a:hover{background:var(--border);color:var(--accent)}.nav-h3{padding-left:18px;color:var(--muted)}
    \\.content{flex:1;min-width:0;max-width:980px;padding:32px 44px 72px}
    \\h1{font-size:30px;margin:0 0 12px}h2{font-size:22px;margin:34px 0 10px;padding-bottom:6px;border-bottom:1px solid var(--border)}h3{font-size:17px;margin:20px 0 8px}
    \\code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:13px;background:var(--code-bg);padding:2px 5px;border-radius:4px}
    \\.code-wrap{position:relative;margin:12px 0 18px}pre{margin:0;padding:14px 16px;border:1px solid var(--border);border-radius:8px;background:var(--code-bg);overflow-x:auto}
    \\pre code{background:transparent;padding:0;font-size:13px;line-height:1.5}.copy-btn{position:absolute;top:8px;right:8px;border:1px solid var(--border);background:var(--bg);color:var(--muted);border-radius:5px;padding:3px 8px;font-size:11px;cursor:pointer}
    \\table{width:100%;border-collapse:collapse;margin:12px 0 20px;font-size:13.5px}th,td{border:1px solid var(--border);padding:7px 10px;text-align:left;vertical-align:top}th{background:var(--card)}
    \\.api-card{margin:18px 0 28px}.summary{color:var(--muted);margin-top:4px}
    \\.kw{color:var(--kw);font-weight:600}.bi{color:var(--bi)}.st{color:var(--st)}.nu{color:var(--nu)}.cm{color:var(--cm);font-style:italic}
    \\.hidden{display:none !important}@media(max-width:840px){body{flex-direction:column}.sidebar{width:100%;height:auto;position:static}.content{padding:20px}}
    \\</style>
    \\</head>
    \\<body>
    \\
;

const html_tail =
    \\<script>
    \\const search=document.getElementById('search');
    \\document.addEventListener('keydown',e=>{if(e.key==='/'&&document.activeElement!==search){e.preventDefault();search.focus()}});
    \\search.addEventListener('input',()=>{
    \\  const q=search.value.trim().toLowerCase();
    \\  for(const row of document.querySelectorAll('.api-row'))row.classList.toggle('hidden',!!q&&!row.textContent.toLowerCase().includes(q));
    \\  for(const card of document.querySelectorAll('.api-card')){
    \\    const hasVis=[...card.querySelectorAll('.api-row')].some(r=>!r.classList.contains('hidden'));
    \\    card.classList.toggle('hidden',!!q&&!hasVis&&!card.dataset.filter.toLowerCase().includes(q));
    \\  }
    \\});
    \\for(const btn of document.querySelectorAll('.copy-btn')){
    \\  btn.addEventListener('click',()=>{
    \\    navigator.clipboard?.writeText(btn.nextElementSibling.textContent||'');
    \\    btn.textContent='Copied';setTimeout(()=>{btn.textContent='Copy'},1200);
    \\  });
    \\}
    \\</script>
    \\</body>
    \\</html>
    \\
;
