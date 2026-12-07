# zig-high (`zhigh`) Feature Guide

`zig-high` brings Go/Kotlin/TypeScript ergonomics to **Zig 0.17** with **Data-Oriented Design (DOD)**, zero Rust dependencies, zero `runtime.init` boilerplate in ambient mode, and an optional patched compiler (`0.17.0+zhigh`) for short lambdas, auto-GC closures, `?.` optional chaining, and value-semantic `==`/`!=`.

## 1. Quickstart & Toolchain Bootstrap

Add `zig-high` to your `build.zig.zon`, import the `zhigh` module, and write normal Zig functions:

```zig
// In build.zig:
const zhigh_dep = b.dependency("zig_high", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zhigh", zhigh_dep.module("zhigh"));

// Optional: auto-build & re-exec with the 0.17.0+zhigh extended compiler:
const High = @import("zig_high");
if (!@hasDecl(std.zig, "has_zhigh_extensions")) {
    High.bootstrap(b, target, optimize, .{ "install", "run", "test" });
    return;
}
```

Or use `High.bootstrapWithArgs(b, target, optimize, .{ ... }, &.{ ... })` to forward custom `-D` flags to the child build under `0.17.0+zhigh`. Notice there is no `runtime.init()` required in `.ambient` mode — `zhigh` initializes `std.Io` and Boehm GC lazily on first use.

## 2. `0.17.0+zhigh` Language Extensions

When compiled with `./compiler/out/bin/zig` (detected via `zhigh.has_compiler_extensions`), arrow/block lambdas infer types, capture local `var` bindings on the GC heap across escaping closures, coerce to `zhigh.Fn(Sig)` or raw `*const fn (...)`, dispatch `f(args...)` on callable structs, unwrap chains and method calls via `?.`, iterate directly over iterators and containers (`for (zhigh.fs.lines(s)) |l|`, `for (&list) |*x|`), and compare slices/`String`/`Symbol`/structs with `==` and `!=`:

<!-- doctest:ext -->
```zig
const Profile = struct { email: ?[]const u8, tier: u8 };
const User = struct { name: []const u8, profile: ?Profile = null };

// Escaping closure: captured `var` auto-promotes to the GC heap.
const makeCounter = (start: i64) => {
    var n = start;
    return fn () i64 {
        n += 1;
        return n;
    };
};
const tick: zhigh.Fn(fn () i64) = makeCounter(10);
try std.testing.expectEqual(@as(i64, 11), tick());
try std.testing.expectEqual(@as(i64, 12), tick());

// Stateless arrow lambda coerces directly to a C/Zig function pointer.
const mul3: *const fn (i64) i64 = x => x * 3;
try std.testing.expectEqual(@as(i64, 21), mul3(7));

// Curried closures & functor call sugar `f(x)`.
const affine = (a: i64) => (b: i64) => a * b + 1;
try std.testing.expectEqual(@as(i64, 13), affine(3)(4));

// Null-safe optional chaining (`?.`) across nested structs & Map lookups.
var users = zhigh.Map([]const u8, User).init();
users.put("ada", .{ .name = "Ada", .profile = .{ .email = "ada@zhigh.dev", .tier = 3 } });
users.put("bob", .{ .name = "Bob", .profile = null });
try std.testing.expect((users.get("ada")?.profile?.email orelse "") == "ada@zhigh.dev");
try std.testing.expect(users.get("bob")?.profile?.email == null);
try std.testing.expect(users.get("missing")?.profile?.tier == null);
```

## 3. Strings, Unicode & Regex

`zhigh.String` is a **24-byte value type** with 23-byte Small-String Optimization (no heap allocation for short strings), backed by `utf8proc` (`NFC`/`NFD`/`NFKC`/`NFKD`, casing, graphemes) or pure-Zig Unicode. `zhigh.mustRe` / `zhigh.re` wrap PCRE2 10.47 UTF-8+UCP with a pure-Zig `PikeVM` fallback.

<!-- doctest -->
```zig
const s = zhigh.str("  café e\u{0301}clair  ").trim().normalize(.nfc).toUpper();
try std.testing.expectEqualStrings("CAFÉ ÉCLAIR", s.bytes());
try std.testing.expect(zhigh.str("short-sso").isInline());

var sb = zhigh.StringBuilder.init();
sb.appendFmt("{s}:{d}", .{ "port", 8080 });
try std.testing.expectEqualStrings("port:8080", sb.slice());

const pat = zhigh.mustRe("(?<k>[a-z]+)=(?<v>\\d+)");
const m = pat.find("hdr port=8080 end").?;
try std.testing.expectEqualStrings("port", m.named("k").?);
try std.testing.expectEqualStrings("8080", m.named("v").?);

const lines = zhigh.fs.lines("alpha\r\nbeta\ngamma").seq().count();
try std.testing.expectEqual(@as(usize, 3), lines);
```

With `0.17.0+zhigh`, string literals coerce straight into `zhigh.String`, and `m.group(i)` / `String` compare with `==` and `!=`:

<!-- doctest:ext -->
```zig
const tag: zhigh.String = "svc:auth";
const pat = zhigh.mustRe("^([a-z]+):(\\d+)$");
const m = pat.find("task:42").?;
try std.testing.expect(tag == "svc:auth");
try std.testing.expect(m.group(1) == "task" and m.group(2) != "99");
```

## 4. Collections, Scanners, Lazy Pipelines & Stock-Zig Closures

`List(T)`, `Map(K, V)`, `Set(T)`, `zhigh.scan`/`zhigh.ascii`, and lazy `Sequence` combinators (`filterMap`, `extendSeq`, `seq.fromIter`) work seamlessly in both stock Zig 0.17 (via `zhigh.closure`, `zhigh.bind`, `zhigh.op`) and `0.17.0+zhigh` (via `x => ...` and universal `for (...)`):

<!-- doctest -->
```zig
const nums = zhigh.listOf(.{ -5, 10, 25, -2, 40 });
const total = nums.seq()
    .filter(zhigh.gt(0))
    .map(zhigh.op.mul(@as(i64, 2)).then(zhigh.op.add(@as(i64, 1))))
    .sum();
// (10*2+1) + (25*2+1) + (40*2+1) = 21 + 51 + 81 = 153
try std.testing.expectEqual(@as(i64, 153), total);

const min_keep: i64 = 20;
const kept = nums.seq().filter(zhigh.bind(.{min_keep}, struct {
    pub fn _(min: i64, x: i64) bool {
        return x >= min;
    }
})).count();
try std.testing.expectEqual(@as(usize, 2), kept);

const scores = zhigh.mapOf(.{ .alice = 10, .bob = 25 });
try std.testing.expectEqual(@as(i64, 25), scores.get("bob").?);
try std.testing.expectEqual(@as(usize, 3), zhigh.setOf(.{ 1, 2, 2, 3 }).count());

const acc = zhigh.closure(.{0}, struct {
    pub fn _(n: *i64, delta: i64) i64 {
        n.* += delta;
        return n.*;
    }
});
try std.testing.expectEqual(@as(i64, 5), acc.call(5));
try std.testing.expectEqual(@as(i64, 12), acc.call(7));
```

## 5. Data-Oriented Design (`Table`, `Pool`/`Handle`, `Symbol`)

`Table(Row)` stores fields in Struct-of-Arrays columns with zero-copy contiguous slices (`column(.field)`); `Pool(T)` issues pointer-free 64-bit generational `Handle(T)` keys; `Symbol` / `sym()` provide global thread-safe string interning:

<!-- doctest -->
```zig
const Entity = struct { kind: zhigh.Symbol, x: f32, vx: f32 };
var tbl: zhigh.Table(Entity) = .{};
_ = tbl.insert(.{ .kind = zhigh.sym("drone.alpha"), .x = 1.0, .vx = 2.5 });
_ = tbl.insert(.{ .kind = zhigh.sym("drone.beta"), .x = 4.0, .vx = -1.0 });

for (tbl.column(.x), tbl.constColumn(.vx)) |*x, vx| {
    x.* += vx * 2.0;
}
try std.testing.expectApproxEqAbs(@as(f32, 6.0), tbl.get(0).x, 0.001);
try std.testing.expectEqual(zhigh.sym("drone.alpha"), tbl.get(0).kind);

var pool: zhigh.Pool(u32) = .{};
const h = pool.insert(99);
try std.testing.expectEqual(@as(u32, 99), pool.get(h).?.*);
try std.testing.expect(pool.remove(h));
try std.testing.expect(pool.get(h) == null);
```

## 6. Structured Concurrency (`sync`)

Built on Zig 0.17 `std.Io` with automatic Boehm GC worker-thread stack registration (`runtime.onThreadEnter()`), offering `Chan(T)`, `WaitGroup`, `ErrGroup`, `Promise`/`Future(T)`, `zhigh.all`, and `zhigh.select`:

<!-- doctest:ext -->
```zig
const ch = zhigh.chan(i64, 4);
var wg: zhigh.WaitGroup = .{};
for (1..5) |i| {
    const val: i64 = @intCast(i * 10);
    wg.spawn(() => ch.send(val));
}
wg.closeWhenDone(ch);

var sum: i64 = 0;
while (ch.recv()) |v| sum += v;
wg.wait();
try std.testing.expectEqual(@as(i64, 100), sum);

var fut = zhigh.future(() => @as(i64, 21) * 2);
const pair = zhigh.all(.{ () => @as(i64, 7), () => @as(i64, 8) });
try std.testing.expectEqual(@as(i64, 42), fut.await());
try std.testing.expectEqual([2]i64{ 7, 8 }, pair);

const Race = union(enum) { fast: i64, slow: i64 };
const win = zhigh.select(Race, .{
    .fast = () => @as(i64, 11),
    .slow = () => {
        zhigh.sleepMs(15);
        return @as(i64, 22);
    },
});
try std.testing.expect(win == .fast and win.fast == 11);

var eg: zhigh.ErrGroup = .{};
eg.spawn(() => error.UpstreamTimeout);
try std.testing.expectError(error.UpstreamTimeout, eg.wait());
```

## 7. Stackless Coroutines (`coro`)

`unfold`, `gen`, and `makeCoro` are stackless value-type state machines (`0` OS threads), and `Scheduler` multiplexes cooperative tasks over `AsyncQueue(T)` and `Oneshot(T)` on a single thread:

<!-- doctest -->
```zig
const Counter = struct {
    cur: i64 = 1,
    fn next(self: *@This()) ?i64 {
        const v = self.cur;
        self.cur += 1;
        return v;
    }
};
const first4 = zhigh.unfold(Counter{}, Counter.next).seq().take(4).sum();
try std.testing.expectEqual(@as(i64, 10), first4);

const AccCoro = struct {
    sum: i32 = 0,
    pub fn step(self: *@This(), cx: *zhigh.StepCtx(i32, i32), input: i32) zhigh.Poll(i32, i32) {
        if (input == 0) return cx.finish(self.sum);
        self.sum += input;
        return cx.yieldAt(0, self.sum);
    }
};
var coro = zhigh.makeCoro(AccCoro{});
try std.testing.expectEqual(@as(i32, 3), coro.resumeWith(3).yielded);
try std.testing.expectEqual(@as(i32, 8), coro.resumeWith(5).yielded);
try std.testing.expectEqual(@as(i32, 8), coro.resumeWith(0).done);

var sched: zhigh.Scheduler = .{};
defer sched.deinit();
var q = zhigh.asyncQueue(i64, 4);
defer q.deinit();

const Task = struct {
    q: *zhigh.AsyncQueue(i64),
    pub fn poll(self: *@This(), cx: *zhigh.CoroCtx) zhigh.TaskPoll(i64) {
        _ = self.q.pollSend(cx, 12);
        return .{ .ready = switch (self.q.pollRecv(cx)) {
            .item => |v| v * 2,
            else => 0,
        } };
    }
};
const h = sched.spawn(Task{ .q = &q });
sched.run();
try std.testing.expectEqual(@as(i64, 24), sched.result(h));
```

## 8. Everyday Batteries (`json`, `fs`/`path`, `cli`, `time`, `errors`, `http`)

JSONC parsing + `camelCase`<->`snake_case` binding, `zhigh.j` dynamic queries, struct-driven `cli.parseSlice`, `Duration`/`DateTime`, thread-local `errors` frames, and table-driven `http.Router`:

<!-- doctest -->
```zig
// Dynamic JsonValue (`zhigh.j`), path queries, and lenient JSONC struct binding
var doc = zhigh.j(.{ .limits = .{ .rps = 500 }, .tags = .{ "zig", "dod" } });
doc.setPath("limits.burst", 1000);
try std.testing.expectEqual(@as(i64, 1000), doc.query("limits.burst").intOr(0));

const Cfg = struct { max_retries: u8, bind_host: zhigh.String };
const cfg = try zhigh.parseJson(Cfg,
    \\{ // JSONC comments and trailing commas
    \\  "maxRetries": 4, "bindHost": "127.0.0.1",
    \\}
);
try std.testing.expectEqual(@as(u8, 4), cfg.max_retries);

// Comptime CLI parser (with optional `pub const positional = .field;`) & path joining
const Flags = struct {
    port: u16 = 8080,
    verbose: bool = false,
    pub const shorts = .{ .port = 'p', .verbose = 'v' };
};
const parsed = try zhigh.cli.parseSlice(Flags, &.{ "-p", "9090", "-v" });
try std.testing.expectEqual(@as(u16, 9090), parsed.port);
try std.testing.expectEqualStrings("src/main.zig", zhigh.path.join(&.{ "src", "main.zig" }).bytes());

// Duration, DateTime UTC & thread-local ErrorFrame context
const dur = try zhigh.Duration.parse("1m30s");
try std.testing.expectEqual(@as(i64, 90), dur.asSeconds());
const dt = try zhigh.DateTime.parseIso("2026-12-02T12:00:00Z");
try std.testing.expectEqual(@as(u8, 12), dt.toCivil().month);

const failed: error{BadConfig}!void = zhigh.fail(error.BadConfig, "invalid port {d}", .{parsed.port});
try std.testing.expectError(error.BadConfig, failed);
try std.testing.expect(zhigh.lastError() != null);
zhigh.clearError();

// Data-oriented HTTP Router route registration
var router = zhigh.Router.init();
router.get("/health", struct {
    fn handle(_: *zhigh.HttpRequest) !zhigh.HttpResponse {
        return zhigh.HttpResponse.text(.ok, "ok");
    }
}.handle);
```

## 9. Build Flags, Scoped Arenas & Hot-Reload Plugins

| Flag | Values | Default | Notes |
| :--- | :--- | :--- | :--- |
| `-Dcontext` | `ambient`, `explicit` | `ambient` | Ambient uses default runtime; `explicit` requires `Allocator`/`std.Io` args everywhere. |
| `-Doom` | `panic`, `error` | `panic` / `error` | `panic` unwraps OOM cleanly in fluent chains (`s.trim().toUpper()`). |
| `-Dmem` | `gc`, `mimalloc`, `std` | `gc` | Boehm GC (`bdwgc`), `mimalloc`, or pure-Zig `std.heap.smp_allocator`. |
| `-Dunicode` | `utf8proc`, `zig` | `utf8proc` | Full Unicode normalization/graphemes or pure-Zig fallback. |
| `-Dregex` | `pcre2`, `zig` | `pcre2` | PCRE2 10.47 UTF-8+UCP or linear-time PikeVM fallback. |
| `-Dhttp` ... | `true`, `false` | `true` | Also toggle `-Dstrings`, `-Dregex`, `-Dcollections`, `-Ddod`, `-Dsync`, `-Dcoro`, `-Derrors`, `-Dtime`, `-Djson`, `-Dfs`, `-Dcli`. |

Inside `.ambient` mode, override the allocator temporarily with `const scope = zhigh.runtime.withAllocator(frame_arena); defer scope.deinit();`, use `zhigh.ScopedArena` for fast scratch work, or use `zhigh.Arc(T)`/`zhigh.Rc(T)` for deterministic refcounting. When embedding `zhigh` inside hot-reloadable `.dylib` plugins, configure `.mem = .std` (or scope allocations via `withAllocator`) and avoid invoking `runtime.defaultIo()` inside the plugin so no `atexit` handler points into `dlclose`d plugin code.
