# TODO

Status as of 2026-07-03.  "Verified" below means byte-for-byte identical
output compared against native libjpeg-turbo 3.1.4 (`djpeg`/`cjpeg`) on the
test corpus (synthetic images in gray/4:4:4/4:2:2/4:4:0/4:2:0, even and odd
dimensions, plus 10 real-world progressive photos).

## Verified working — decompression (94-case battery, bit-exact vs djpeg)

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
- External colormap quantization (djpeg `-map` parity, byte-exact): PPM map
  reading with duplicate-color dedup (`tool/dec_quant.dart map <file>`, ports
  rdcolmap.c), FS/none/ordered dithering, 32- and 256-color maps,
  baseline/progressive/odd-dim inputs, and the gray fallback (jdmaster
  discards the map when out_color_components != 3 and uses 1-pass gray
  quantization, as in C).  `jpegNewColormap` was a stub (quantizer switch
  and newColorMap notification commented out — colormap swaps between
  buffered-image passes would have reused the stale inverse-colormap
  cache); now ported and verified via the buffered-image invariant that
  each externally-mapped output pass equals the plain external-quant
  decode with the same map.
- Merged (non-fancy) upsampling ("-nosmooth" path), h2v1 and h2v2
- Partial decompression (`jpegSkipScanlines` / `jpegCropScanline`,
  bit-exact vs djpeg `-skip`/`-crop`, 30 battery cases + real-photo spot
  checks): aligned/unaligned/tiny/to-bottom skips, unaligned and narrow
  crops (incl. the downsampled_width<2 upsampler re-init), across fancy
  h2v2 (context rows), plain, and merged upsamplers, gray, odd dims,
  progressive (buffered multi-scan path), arithmetic and DRI single-scan
  entropy-discard, N/8 scaling, and 1-pass quantization.  The old Dart
  skip was a stub (single-scan skip never advanced the entropy decoder;
  no main-controller/upsampler state resets) — now a faithful port of
  jdapistd.c incl. read_and_discard_scanlines (noop convert/quantize
  swap), increment_simple_rowgroup_ctr, and wraparound-pointer fixes;
  the discard loop decodes into a scratch MCU instead of C's NULL
  fast path (identical output).  jpegCropScanline gained the merged
  out_row_width update and the jinitUpsamplerNoAlloc re-init.  C-parity
  caveat: djpeg itself (3.1.4 and 3.2.0) emits corrupt output for
  merged-h2v2 skips when an odd number of rows was read before skipping
  (stale spare row shifts all later rows by one and the decoder runs off
  the end); the port reproduces C's shifted output bit-exactly except
  C's final garbage row, so the battery pins the even-prefix case only.
- `jpegReadCoefficients` (transcoding read side)
- Buffered-image mode (`jpegStartOutput`/`jpegFinishOutput`): every output
  pass byte-compared against a C driver built from the libjpeg-turbo 3.2.0
  sources (no SIMD), over progressive/arithmetic-progressive/DRI-progressive/
  baseline/gray/odd-dim inputs, both the absorb-all schedule and the
  incremental (decode-while-consuming) schedule, plus 1-pass and 2-pass
  color quantization with dummy passes (20 cases, all passes identical).
  The in-tree battery keeps the no-native-tooling invariants: final pass ==
  djpeg plain decode, absorb-all == incremental.
- Input suspension / streaming sources: new `jpegStreamSrc` push-style
  suspending source (addBytes/end, compacting window, pending-skip
  handling per libjpeg.txt).  Chunk-fed decode (chunk sizes down to 1
  byte) is byte-identical to the mem-src/djpeg decode across baseline,
  progressive, DRI (row/block/progressive), lossless (incl. 16-bit and
  DRI), gray, odd dims; truncated streams (end() mid-file) match mem-src
  truncated decode; buffered-image mode works over the streaming source;
  arithmetic fails with jerrCantSuspend exactly like C.  saveMarkerReal
  resumes incrementally across suspensions like C (persistent
  curMarker/bytesRead plus INPUT_SYNC-style restart-point commits mid-copy,
  emulated via sync fields on the marker reader that _withRewind restores
  to); verified by extracting a 150 KB three-chunk ICC profile fed 1 byte
  per suspension, byte-identical to mem-src extraction and the original.
  Latent suspension bugs fixed along the way (all invisible to mem-src):
  jdhuff processed restarts at the bottom of decode_mcu without calling
  read_restart_marker and mutated the DC predictors in place (now: restart
  at top via the real marker reader, working-copy predictors written back
  on MCU completion, as in C); jdmarker consumed bytes directly from the
  source, so a mid-marker suspension lost position (now: dispatch-level
  rewind emulating C's commit-on-INPUT_SYNC discipline); the input
  controller never routed consume_input back to marker reading after the
  output side finished a scan, so jpegFinishDecompress never terminated
  under suspension (every driver had been ignoring its return value);
  jpegMemSrc now installs jpegResyncToRestart as the default resync
  method (was null, which would crash corrupt-restart streams).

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
- -roll (shift with wraparound): byte-identical to jpegtran 3.2.0 (built
  from the sibling libjpeg-turbo source tree) across positive/negative/
  single-axis offsets on baseline, progressive, odd-dimension, and
  grayscale inputs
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

Three optimization passes, all re-verified bit-exact after every step:

1. Typed-data pass: sample rows `Uint16List`, coefficient blocks
   `Int16List` (wrap semantics match C JCOEF casts), lookup tables
   `Int32List`; per-MCU bit-reader state and IDCT workspaces reused.
2. Macro-style pass (mirrors the C macro discipline): the Huffman
   decode inner loops (jdhuff decode_mcu, all four jdphuff MCU
   routines) keep the bit-reader registers in locals with the
   HUFF_DECODE lookahead fast path inlined; jpeg_fill_bit_buffer has a
   Uint8List fast byte loop; the encoder emits through local put-buffer
   registers with a stuffed 8-byte flush; the islow IDCT/FDCT,
   quantization (Int64List reciprocal divisors — entries reach 2^32),
   color conversion (both directions), upsampling, merged upsampling,
   and downsampling all run monomorphic typed inner loops; range
   limiting is a Uint8List table; JPEG_NBITS uses `int.bitLength`.
   Converters have a `Uint8List` fast path for the caller's row buffer,
   so passing `Uint8List` rows to jpegReadScanlines/jpegWriteScanlines
   is noticeably faster than `List<int>` rows.

3. Arithmetic + lossless coder pass: the lossless Huffman coders
   (jdlhuff/jclhuff) got the same macro treatment (locals-in-registers
   bit I/O, inlined lookahead, flattened Int32List row/column pointers,
   cached working state); the diff/undiff buffers and the encode-side
   prediction rows are Int32List and the predictor/undifference and
   point-transform loops are typed; the arithmetic coders
   (jdarith/jcarith) keep their A/C/CT registers in locals per call,
   the probability state bins are Uint8List, and jpegAritab is an
   Int32List.  The IDCT passes also now load each column/row once
   (shared by the zero test and the compute path), and the null
   converter got the same typed/Uint8List treatment as the RGB one.

AOT-compiled benchmark (Apple Silicon, single-threaded); "u8" = user
row buffers are Uint8List (what an image-decoding app would pass):

| Case                              | typed-list pass | now  | now (u8) |
|-----------------------------------|-----------------|------|----------|
| decode 1632x1224 progressive 420  | 88 ms           | 54 ms| 39 ms    |
| decode 768x1024 baseline 420 q90  | 30 ms           | 18 ms| 13 ms    |
| decode 768x1024 arithmetic 420    | 33 ms*          | 30 ms|          |
| decode 768x1024 lossless psv1 RGB | 72 ms*          | 30 ms|          |
| encode 768x1024 to q85 420        | 53 ms           | 20 ms|          |

(* measured after pass 2; passes 1-2 did not touch these coders.)

Native djpeg decodes the baseline case in ~4 ms of process wall time,
so roughly a 3x gap remains (from ~6x).  The arithmetic decoder's
remaining cost is the out-of-line per-bit arith_decode call — the C
library structures it the same way, so further gains there would mean
inlining it into the five MCU routines (large, low value).  Anything
further is diminishing returns; each step must be re-verified against
the batteries (see `tool/dec_all.dart` and the battery workflow below).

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

### Compression

- **CMYK/YCCK and extended-format input** — untested (as on decode side).
- **12-bit lossy encode** — same precision parameterization as decode.
- **Custom scan scripts** (`scan_info` beyond `jpegSimpleProgression`) —
  validate_script is ported but only exercised via simple progression.

(Input smoothing is now verified: byte-identical to `cjpeg -smooth` across
factors 1..100, 420/444/422/440/411/gray, odd dims, progressive/optimize —
56 cases.  Fixing it required porting C's context-row "fake buffer"
wraparound in jcprepct and the ascending-column recurrence in
fullsize_smooth_downsample; `tool/enc.dart` gained `-smooth N`.)

### Other

- **The batteries run under `dart test`** (`test/battery_test.dart`):
  a deterministic corpus is synthesized with cjpeg at setup, then the
  decode battery (bit-exact vs djpeg incl. truncated/corrupt, scaling,
  -nosmooth, quantization), the encoder battery (byte-identical vs
  cjpeg across the option matrix, incl. the -smooth cases), the
  transform battery (byte-identical vs jpegtran incl. drop and, on
  jpegtran >= 3.2, -roll), the buffered-image battery (both schedules;
  final pass vs djpeg), and the streaming-source battery (chunk-fed
  suspension incl. chunk=1, truncated streams, buffered-image over
  streaming, arithmetic CantSuspend parity) execute on every test run.
  All tests skip cleanly when the native tools are not on PATH.  The
  test reuses the tool/ drivers via direct imports, so manual battery
  runs and `dart test` share code.
- **Version skew note**: the port tracks the libjpeg-turbo 3.2.0
  sources.  djpeg 3.1.x renders one specific mid-scan progressive
  truncation differently than 3.2.0; the port matches 3.2.0 bit-exactly
  (verified against a locally built 3.2.0 djpeg), and the affected test
  case skips itself on older djpeg.  Also, jpegtran 3.2.0 still crashes
  on gray-into-color -drop ("Bogus virtual array access"), so that case
  remains un-comparable (the Dart output djpeg-decodes bit-exactly).
- Verification tools live in `tool/`: `dump_coefs.dart`,
  `dump_coefs_trans.dart`, `dec.dart` (plain decode to PNM),
  `dec_all.dart` (manifest-driven batch decoder — one VM run for the
  whole battery), `dec_scale.dart`, `dec_quant.dart` (also `map <file>`
  mode = djpeg -map), `dec_partial.dart` (djpeg -skip/-crop equivalent),
  `dec16.dart`, `dec_ns.dart`, `enc.dart` (cjpeg-equivalent driver),
  `tran.dart`
  (jpegtran-equivalent driver incl. -wipe/-drop/-icc), `icc_extract.dart`,
  `bench.dart` (optional 4th arg `u8` decodes into Uint8List rows),
  `dec_buf.dart` (buffered-image driver; pairs with `cdec_buf.c`, the
  C reference driver with identical logic — build it against a
  no-SIMD static libjpeg 3.2.0: `cmake -S ../libjpeg-turbo -B <dir>
  -DWITH_SIMD=0 -DENABLE_SHARED=0 && cmake --build <dir>`, then
  `cc tool/cdec_buf.c -I../libjpeg-turbo/src -I<dir> <dir>/libjpeg.a`),
  `dec_stream.dart` (chunk-fed suspending-source driver, also
  -bufimage/-bufinc/-limit modes).
  Pair `enc.dart`/`tran.dart` with cjpeg/jpegtran via byte comparison,
  and the decode tools with a C dumper built against Homebrew
  jpeg-turbo headers.
- Battery workflow (the shell wrappers live in session scratch space,
  but are one-liners to recreate): generate djpeg references once —
  for each corpus file run `djpeg [flags] -outfile r_<name>.pnm in.jpg`
  and append `d_<name>.pnm <mode> in.jpg` to a manifest, where mode is
  `plain`, `ns` (-nosmooth), or `s<N>` (-scale N/8); then per code
  change run `dart run tool/dec_all.dart manifest.txt` and `cmp` each
  `d_*` against its `r_*` (delete stale `d_*` first, and fail loudly if
  the decoder log contains an unhandled exception).  The 94 cases
  cover every corpus jpg (baseline/progressive/arithmetic/lossless
  2..16-bit, DRI, truncated/corrupt, odd dims, all subsamplings, ICC),
  two real photos, N=1..16 scaling on baseline+progressive, and three
  -nosmooth cases; row buffers alternate Uint8List / List<int> to
  exercise both converter paths.  Encoder side: `enc.dart` vs `cjpeg`
  byte-compare across the mode matrix (qualities, subsamplings, gray,
  odd dims, -optimize, -progressive, -arithmetic, -restart, lossless
  psv/Pt); transforms: `tran.dart` vs `jpegtran` incl. non-aligned
  -crop and -drop; quantization: `dec_quant.dart` vs `djpeg -colors`.
