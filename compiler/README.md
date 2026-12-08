# `zig-high` Compiler Fork (`0.17.0+zhigh`)

A minimal, rebase-friendly fork of Zig `0.17.0` stored as a single patch
(`compiler/patches/0001-zhigh-extensions.patch`). Because `compiler/build_fork.sh`
links against Homebrew's prebuilt `llvm@22`, `lld@22`, and `zstd` (`libzigcpp.a`
only via CMake), building the compiler takes under a minute without compiling
LLVM or Clang.

## Syntax Extensions Enabled (`std.zig.has_zhigh_extensions == true`)

1. **Zero-Boilerplate Lambdas & Auto-GC Escaping Closures**:
   - Arrow (`x => x * scale + 1`, `(a, b) => a + b`, `() => expr`) and Zig-native (`fn () { ... }`, `fn (x) { ... }`, `fn (x) i64 { ... }`, `fn (x) !T { ... }`, `fn (x: i64) i64 => ...`) lambdas with automatic block return-type and inferred error-set deduction.
   - Lexical mutable `var` capture (`x => { acc += x; }`) plus automatic Boehm GC promotion (`GC_malloc_atomic` / `GC_malloc`) for captured local `var` bindings when `-Dmem=gc` is active — escaping closures like `var n = start; return fn () { n += 1; return n; };` share heap state with zero `zhigh.box` boilerplate.
   - Nested curried closures (`(a: i64) => (b: i64) => a + b + outer`).
   Each lambda lowers in `AstGen` to an anonymous callable struct with captured
   environment `__env` (by value for `const`, by pointer `*T` for mutable `var`)
   and `pub fn call(__self: *const @This(), ...)`.
2. **Unified Container Coercion & Functor Protocols (`__zhigh_can_coerce`, `__zhigh_can_eql`)**:
   - Any `struct`, `enum`, or `union` can opt into single-hop coercion (`__zhigh_can_coerce` + `__zhigh_from_comptime` / `__zhigh_from_runtime`) and cross-type `==` / `!=` (`__zhigh_can_eql` + `eql`):
     - `zhigh.Fn(Sig)` coerces lambdas, functions, and callable structs in `-Dcontext=ambient -Doom=panic`, and stateless lambdas coerce directly to raw `*const fn (...) ...` (including `callconv(.c)`).
     - `zhigh.String` coerces comptime literals at zero heap cost in all modes and runtime `[]const u8` in `-Dcontext=ambient -Doom=panic`, with peer resolution across `if` / `orelse` / `listOf`.
     - `zhigh.Symbol` (`enum(u32)`) coerces `.tag` and `"..."` literals via per-literal cached atomic IDs and compares directly against `.tag`, `"..."`, runtime slices, and `String` with zero table insertion.
   - Zero-`struct` lambdas also work directly inside `zhigh.bind`, `zhigh.lam`, `zhigh.closure`, `zhigh.unfold`, `zhigh.gen`, and `Scheduler.spawn`.
   - Calling any `struct` (or `*struct`) declaring `pub fn call` via direct or field syntax (`f(args...)`, `acct.deposit(50)`) dispatches to `.call(args...)`.
3. **Null-Safe Optional Chaining (`?.`)**:
   - `user?.profile?.email` and `user?.method(args...)` unwrap `user` safely, skip argument evaluation when `null`, and flatten optional return types across chains, evaluating to `null` if any link is `null`.
4. **Value-Semantic `==` and `!=`**:
   - String literals remain `*const [N:0]u8` by default (preserving `std.fmt`, `"a" ++ "b"`, `@import`, and C FFI), while `==` and `!=` support slices/string literals (`s == "task:12"`, `?[]const u8 == "true"`, `"yes" != "no"`), binary `.eql` / `__zhigh_can_eql` types (`String`, `Symbol`, `List`, `Map`, `Set`, `DateTime`, `JsonValue`, or custom user types like comptime-parsed `SemVer`), arrays, tagged unions, and plain value structs (stock Zig also supports `zhigh.eql(a, b)` and `s.eql(...)`).
5. **Universal `for (...)` Protocol**:
   - `for` loops iterate directly over `.next(*Self) ?Item` iterators (`zhigh.fs.lines`, `zhigh.scan.lineSpans`, `std.mem.tokenizeAny`), `.iterator()` / `__zhigh_for_iter` containers (`Map`), and `__zhigh_for_slice` / `__zhigh_for_slice_mut` containers (`List`, `Set`, `OrderedRing`), including `&container` mutable pointer captures (`for (&list) |*x|`) and multi-input range bounds (`for (iter, 0..)`, `for (&iter, 0..80)`).

## Examples & Verification

```bash
./compiler/build_fork.sh

# Run individual extension examples or all of them:
./compiler/out/bin/zig build run-extensions
./compiler/out/bin/zig build run-ext-pipeline
./compiler/out/bin/zig build run-ext-concurrency
./compiler/out/bin/zig build run-ext-web
./compiler/out/bin/zig build run-ext-all

# Run compiler extension unit tests & full test suite:
./compiler/out/bin/zig build test-extensions --summary all
./compiler/out/bin/zig build test --summary all
```

| Target | Source | Focus |
| :--- | :--- | :--- |
| `run-extensions` | `../examples/compiler_extensions.zig` | Flagship tour: arrow/block lambdas, `var`/`zhigh.box` capture, currying, `f(x)`, `?.` |
| `run-ext-pipeline` | `../examples/ext_data_pipeline.zig` | DOD `Table`, `Symbol`, `Regex`, `Sequence`, `groupBy`/`associateBy`, sparse `?.` |
| `run-ext-concurrency` | `../examples/ext_concurrency.zig` | `WaitGroup.goFn` + `Chan` pool, `zhigh.allFn`, `Promise.spawnFn`, `ErrGroup.goFn` |
| `run-ext-web` | `../examples/ext_web_service.zig` | Loopback `Server` + `Router` inline closures, `zhigh.box` state, JSON + `?.` |
| `run-ext-all` | — | Builds and runs all four extended-compiler examples |

`zig-high` remains 100% compatible with unmodified stock Zig `0.17.0` via
`zhigh.config.has_compiler_extensions` (`@hasDecl(std.zig, "has_zhigh_extensions")`).

## Re-exporting / Rebasing the Patch

```bash
git -C compiler/zig-fork diff > compiler/patches/0001-zhigh-extensions.patch
```
