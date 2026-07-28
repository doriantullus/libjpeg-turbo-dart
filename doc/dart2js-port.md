# Handoff: making libjpeg_turbo_dart work under dart2js

Status: **not started.** WebAssembly support is already done and verified;
this document covers the remaining work to also support JavaScript builds.

Read this whole file before writing code. The problem is not a list of bugs —
it is one semantic mismatch that recurs in ~600 places, and the wrong fix
strategy will silently cost throughput on every platform.

## Why this is needed at all

`flutter build web --wasm` emits **both** `main.dart.wasm` and a `main.dart.js`
fallback bundle. Browsers without WebAssembly garbage collection load the
fallback. There is no flag to suppress it (checked against Flutter 3.44.4:
`--wasm` is documented as "Compile to WebAssembly (with fallback to
JavaScript)"). So today, on a pre-WasmGC browser, a correctly built Flutter app
hits `JpegUnsupportedRuntimeError` from `lib/src/jplatform.dart`.

**Before doing any of this work, confirm it is still worth doing.** WasmGC
requires Chrome 119+, Firefox 120+, Safari 18.2+. If the target audience's
browser telemetry no longer includes meaningful pre-WasmGC traffic, the correct
outcome is to close this out and keep the guard. This is a large, invasive,
performance-sensitive change; do not start it on principle.

## The root cause

When Dart is compiled to JavaScript, `int` is an IEEE double and the bitwise
operators are defined on **unsigned 32-bit** values. Verified empirically at
`-O0` with runtime (non-constant-folded) values:

| Expression        | Dart VM / wasm    | dart2js         | Note |
|-------------------|-------------------|-----------------|------|
| `-181 >> 3`       | `-23`             | `4294967273`    | = -23 mod 2^32; **value is right, sign is lost** |
| `-1 >> 3`         | `-1`              | `4294967295`    | |
| `-1 << 4`         | `-16`             | `4294967280`    | |
| `-181 \| 0`       | `-181`            | `4294967115`    | |
| `1 << 50`         | `1125899906842624`| `0`             | **shifts are 32-bit only; unrecoverable** |
| `~(-181)`         | `180`             | `180`           | correct |
| `-181 & 0xff`     | `75`              | `75`            | correct |
| `-181 * 100000`   | `-18100000`       | `-18100000`     | correct |
| `-181 ~/ 8`       | `-22`             | `-22`           | correct |
| `Int64List(n)`    | works             | **throws**      | `UnsupportedError` |

Two consequences that shape the whole fix:

1. `>>`, `<<`, `|` lose the sign. `.toSigned(32)` recovers it — verified:
   `(-181 >> 3).toSigned(32) == -23` on dart2js.
2. `<<` past bit 31 loses the value entirely and `.toSigned(32)` cannot
   help. Those sites need restructuring, not wrapping.

The escape hatch: `*` and `~/` are **exact up to 2^53** on dart2js (verified:
`1234567 * 3000000000 ~/ 4294967296` gives the identical answer on both). All
intermediates in this codebase stay under 2^53, so multiply/divide can stand in
for the wide shifts.

## Known failure sites (reproduced, not theorized)

Compiling a round-trip probe with `dart compile js` and running it under node:

- **Encode** dies immediately: `Int64List not supported on the web`, thrown
  from `_startPassFdctmgr` (`lib/src/jcdctmgr.dart`, allocations at the two
  `Int64List(dctSize2 * 4)` sites).
- **Decode** dies in `yccRgbConvert` (`lib/src/jdcolor.dart`):
  `RangeError (index): Index out of range: index should be less than 1408:
  4294967601`. That index is `2^32 + 305`. Origin is `buildYccRgbTable`, which
  computes `rightShift(dFix(1.40200) * x + dOneHalf, dScaleBits)` with `x`
  running negative from `-centerSample`.

Both are instances of the general problem, not special cases. Fixing only these
two will produce silently wrong pixels elsewhere.

## The work

### 1. Centralize the shift, don't patch call sites

There are **628 non-comment `>>` occurrences across 34 files** in `lib/src/`
(53 of them `>>=`), plus ~354 `<<`. Patching them inline with `.toSigned(32)`
is the obvious move and it is the wrong one, for two reasons: it taxes the VM
and wasm builds — the paths that actually matter for this package's headline
performance — and it is unreviewable at that volume.

Instead route shifts through helpers that compile to a bare operator off-web:

```dart
// Conceptually — measure before committing to a shape.
const bool _js = identical(1, 1.0);           // already in jplatform.dart
int sar(int x, int n) => _js ? (x >> n).toSigned(32) : x >> n;
```

Because `_js` is a compile-time constant, the VM and dart2wasm fold this to
`x >> n`. **Verify that claim with a benchmark rather than trusting it** —
`tool/bench.dart` and `tool/bench_phase.dart` exist for exactly this. If the
helper does not inline cleanly in AOT, fall back to a conditional import
(`jshift_io.dart` / `jshift_js.dart`) so each platform gets a body with no
branch at all. Note that `lib/src/jerror.dart` already uses the conditional
import pattern for its diagnostic sink; follow that precedent.

Note there are already two `rightShift` helpers, `lib/src/jmorecfg.dart:249`
and `lib/src/jdct.dart:67`, both plain `x >> shft`. They are natural seams —
but grep shows most shift sites do **not** go through them, so routing
everything through a helper is itself part of the work.

### 2. Audit each site for sign, don't blanket-wrap

Most of these shifts operate on values that are provably non-negative
(bit-buffer accumulators in `jdhuff.dart`/`jchuff.dart`, marker parsing in
`jdmarker.dart`), where `>>` is already correct on dart2js and wrapping only
adds cost. The ones that matter are the signed fixed-point paths:

- `jdcolor.dart` / `jccolor.dart` — `buildYccRgbTable` and the `DESCALE`-style
  conversions. This is where decode currently dies.
- `jfdct_*.dart` / `jidct_*.dart` — DCT/IDCT butterflies carry negative
  intermediates throughout.
- `jcdctmgr.dart` — see below.
- `jcsample.dart`, `jdsample.dart`, `jdmerge.dart` — rounding/descaling.
- `jquant1.dart`, `jquant2.dart` — error diffusion goes negative.

A useful signal: any shift whose input came from a subtraction, a `dFix(...)`
product, or a `- centerSample` bias is a candidate.

### 3. Rework `jcdctmgr.dart` specifically

This file needs real restructuring, not wrapping:

- `_computeReciprocal` computes `1 << r` where `r = 32 + b` and `b` reaches
  ~18, so `r` reaches ~50. On dart2js that is `0`. Replace with multiplication
  by `4294967296.0 * (1 << b)` or equivalent, staying under 2^53.
- `_quantize` computes `(temp + corr) * recip` (peaks around 2^47) then
  `product >>= shift + 32`. Replace the shift with `~/` by the corresponding
  power of two. **Watch the rounding difference**: `>>` floors toward negative
  infinity, `~/` truncates toward zero, and they disagree on negatives
  (`-181 >> 3 == -23` but `-181 ~/ 8 == -22`). The existing code forces `temp`
  positive before the shift and re-negates after, which makes this safe here —
  confirm that invariant still holds before relying on it.
- The `divisors` arrays are `Int64List` (`jcdctmgr.dart`, two
  `Int64List(dctSize2 * 4)` allocations plus the `as Int64List` casts in
  `_quantize` and `_quantize12`). `Float64List` stores integers exactly to
  2^53 and works on every target, so it is the least invasive substitution; a
  pair of `Int32List`s (hi/lo) is the faster-but-fiddlier alternative.
  Whichever is chosen, the `as Int64List` casts must go with it.

### 4. Remove the guard, and prove it

`lib/src/jplatform.dart` exists solely to fail fast on dart2js. When the port
is correct, delete `checkRuntimeSupported()` and its two call sites in
`jcapimin.dart` / `jdapimin.dart`, and decide whether `isJavaScriptRuntime`
stays exported (it is currently public API, so removing it is breaking —
prefer to keep it and just stop throwing).

## How to verify

The existing test suite (`dart test`, 284 tests) runs on the VM only and reads
fixtures from disk, so it **cannot** be pointed at a browser as-is. Do not
assume green tests mean the JS port works.

What actually works, and what was used to produce every claim in this document:

1. Build a probe package that path-depends on this one, with an entrypoint that
   does a full encode → decode round trip and prints a checksum.
2. `dart run` it for the native baseline. The reference values for a 64x48 RGB
   q85 synthetic image are **1149 bytes, checksum 848194**.
3. `dart compile js probe.dart -o probe.js && node probe.js` — must match.
4. `dart compile wasm probe.dart -o probe.wasm`, then drive it from a tiny
   `.mjs` that calls the generated init module's `compile` / `instantiate` /
   `invoke` exports under node — must still match (guard against regressing
   wasm while fixing JS).
5. Use `-O0` when probing arithmetic semantics, so constant folding does not
   mask a difference.

Only after byte-identical round trips on all three should the real corpus be
brought over — ideally by embedding a handful of the cross-validation fixtures
as byte literals so a browser/node target can run them without file I/O. A JS
build that passes a smoke test but was never run against progressive,
arithmetic, 12-bit, and lossless streams should not be described as working:
those paths have their own dense shift arithmetic.

## Expected cost

Realistically a multi-day change: mechanical in shape, but it touches the
hottest loops in the library, and every edit is a correctness risk in code
whose entire value proposition is byte-exactness. Budget for benchmarking on
native and wasm alongside the JS work, not after it.
