# TODO

Status as of 2026-07-02.  "Verified" below means byte-for-byte identical
output compared against native libjpeg-turbo 3.1.4 (`djpeg`/`cjpeg`) on the
test corpus (synthetic images in gray/4:4:4/4:2:2/4:4:0/4:2:0, even and odd
dimensions, plus 10 real-world progressive photos).

## Verified working — decompression (48-case battery, bit-exact vs djpeg)

- Baseline and progressive Huffman decoding, all common subsamplings
- Arithmetic-coded decoding (sequential + progressive)
- Lossless decoding (all 7 predictors, point transform, 2..16-bit precision)
- Restart markers (DRI) in all five coding modes
- Truncated files (best-effort decode identical to djpeg, including block
  smoothing / DC interpolation for partial progressive files) and corrupt
  bitstreams; invalid markers raise a catchable `JpegError`, as in C
- Scaled decoding, all factors N/8 for N=1..16 (`scaleNum`/`scaleDenom`)
- Color quantization: 1-pass and 2-pass, Floyd-Steinberg / ordered / no
  dithering, color and grayscale
- Merged (non-fancy) upsampling ("-nosmooth" path), h2v1 and h2v2
- `jpegReadCoefficients` (transcoding read side)

## Verified working — jpegtran transforms (byte-identical to jpegtran)

- All lossless transforms: -rotate 90/180/270, -flip horizontal/vertical,
  -transpose, -transverse; with and without -trim; -perfect failure parity
- -crop (iMCU-aligned and non-aligned offsets), -grayscale conversion
- -wipe (even/odd dims, progressive and big-photo inputs)
- -drop: matching quant tables, -trim requantization, and the
  largest-common-denominator merge path for mismatched tables without
  -trim; gray-into-gray and drop into progressive sources.  (Gray-into-
  color drop works in the Dart port but cannot be byte-compared: jpegtran
  3.1.4 itself crashes on that case with "Bogus virtual array access";
  the Dart output decodes bit-exactly via djpeg.)
- ICC profiles: -icc embedding byte-identical (incl. a 150 KB profile
  split across three APP2 chunks), -copy all/icc pass-through identical,
  and jpegReadIccProfile extraction byte-identical to djpeg -icc and to
  the original profile (single- and multi-chunk reassembly)
- Marker copying (-copy none/comments/all; COM and APPn saved via the real
  save_marker implementation)
- latch_quant_tables is now ported (per-scan Q-table snapshots, needed by
  the drop transform and by pathological DQT-redefining streams)
- Works on baseline, progressive, arithmetic, and DRI inputs; output
  re-coding to -progressive / -arithmetic / -optimize
- Verified across all 10 real photos (rot90 sweep) plus synthetic
  even/odd-dimension 420/422/440/gray corpus

## Verified working — compression (byte-identical to cjpeg output)

- Baseline: qualities 10..100, gray/444/422/440/420, odd dimensions,
  `-baseline` quant clamping, restart intervals (rows and blocks),
  Huffman optimization (`-optimize`)
- Progressive (`jpegSimpleProgression` + per-scan optimized tables)
- Arithmetic (sequential + progressive, incl. DAC marker emission)
- Lossless: all 7 predictors, point transform, restart intervals,
  4/8/12/16-bit precision
- Memory destination growth path (multi-megabyte outputs from small
  initial buffers)

## Performance

Sample rows are `Uint16List`, coefficient blocks `Int16List` (wrap
semantics match C JCOEF casts), lookup tables `Int32List`; per-MCU
bit-reader state and IDCT workspaces are reused rather than reallocated.
AOT-compiled benchmark (Apple Silicon, single-threaded):

| Case                              | before | after |
|-----------------------------------|--------|-------|
| decode 1632x1224 progressive 420  | 122 ms | 88 ms |
| decode 768x1024 baseline 420 q90  | 36 ms  | 30 ms |
| encode 768x1024 to q85 420        | 60 ms  | 53 ms |

Native djpeg does the baseline case in ~5 ms, so a ~6x gap remains.  The
next wins would be macro-style rewrites of the Huffman decode inner loop
(locals instead of `BitBufState` fields, as jdhuff.c does with registers)
and of the IDCT column/row passes; both are mechanical but large, and
every step must be re-verified against the bit-exact battery.

## Known gaps / untested areas

### Decompression

- **12-bit lossy decode** — fails cleanly with `JpegError(jerrBadPrecision)`.
  Requires parameterizing by `dataPrecision`: `rangeLimit()` in `jdct.dart`
  (hardcoded MAXJSAMPLE=255/RANGE_MASK=1023, used by every IDCT kernel),
  YCC table builders in `jdcolor.dart`/`jdmerge.dart`, and
  `prepareRangeLimitTable` in `jdmaster.dart`.  (12/16-bit **lossless** is
  implemented and verified, decode and encode.)
- **CMYK / YCCK decode** — code paths exist in `jdcolor.dart` but are
  untested (needs an Adobe-marker test corpus).
- **RGB565 and extended pixel formats** (`extRgb`, `extBgra`, ...) —
  untested; `jdmerge.dart` maps every extended format to the plain-RGB
  routine, so byte orderings other than RGB are wrong in the merged path.
- **External colormap quantization** (`enableExternalQuant`, djpeg `-map`)
  — wired but untested.
- **Buffered-image mode** (`jpegStartOutput`/`jpegFinishOutput`) — untested.
- **Input suspension / streaming sources** — only `jpegMemSrc` exists; the
  suspension plumbing has never been exercised by a suspending source.
- **`jpegSkipScanlines` / `jpegCropScanline`** — ported but untested.

### Compression

- **CMYK/YCCK and extended-format input** — untested (as on decode side).
- **12-bit lossy encode** — same precision parameterization as decode.
- **Custom scan scripts** (`scan_info` beyond `jpegSimpleProgression`) —
  validate_script is ported but only exercised via simple progression.
- **Input smoothing** (`smoothingFactor`) — untested.

### Other

- **jpegtran -roll** — ported in transupp.dart, but the installed
  reference binary (jpegtran 3.1.4) predates the option, so there is
  nothing to byte-compare against yet.  Re-validate when a newer
  jpegtran is available.
- Verification tools live in `tool/`: `dump_coefs.dart`,
  `dump_coefs_trans.dart`, `dec_scale.dart`, `dec_quant.dart`, `dec16.dart`,
  `dec_ns.dart`, `enc.dart` (cjpeg-equivalent driver), `tran.dart`
  (jpegtran-equivalent driver incl. -wipe/-drop/-icc), `icc_extract.dart`,
  `bench.dart`.  Pair `enc.dart`/`tran.dart`
  with cjpeg/jpegtran via byte comparison, and the decode tools with a C
  dumper built against Homebrew jpeg-turbo headers.
