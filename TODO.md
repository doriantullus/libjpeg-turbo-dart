# TODO

Status as of 2026-07-09.  "Verified" below means byte-for-byte identical
output compared against native libjpeg-turbo 3.1.4 (`djpeg`/`cjpeg`) on the
test corpus (synthetic images in gray/4:4:4/4:2:2/4:4:0/4:2:0, even and odd
dimensions, plus 10 real-world progressive photos).

## Verified working — 12-bit lossy (decode + encode, battery now 233 tests)

- Decode bit-exact vs djpeg `-precision 12` across
  baseline/444/422/gray/progressive/arithmetic/optimized/DRI/odd-dims/
  arithmetic-progressive, N/8 scaling, -nosmooth (merged), color
  quantization (2-pass and 1-pass, FS/ordered/none), skip/crop, chunk-fed
  streaming, buffered-image, ifast (`-dct fast`), and grayscale-from-color.
  Shadow recovery (an 8-bit lossy JPEG decoded at `dataPrecision = 12`,
  C's IDCT SCALING_FACTOR = 16) implemented by premultiplying the
  islow/red/float dequant tables ×16 and folding the ×16 into the ifast
  dequant descale (>>12 → >>8; the ifast table would overflow Int32 if
  premultiplied), verified vs a 3.2.0 djpeg build.
- Encode byte-identical vs cjpeg `-precision 12` across the option matrix
  (qualities 5..100 incl. 16-bit Pq=1 DQT emission, subsamplings, gray,
  progressive, arithmetic, optimize, restart, smoothing, baseline
  clamping), plus 12-bit jpegtran transcode (rot90 byte-identical).
- Mechanism: single int pipeline dispatching on `cinfo.dataPrecision`.
  Decode: per-precision range-limit tables (post-IDCT tables unified on
  Uint16List, 1024/16384 entries, mask 1023/16383;
  `cinfo.sampleRangeLimit` 1408/22528 Int32List entries with
  `cinfo.sampleRangeLimitBase` replacing the old global getter); IDCT
  PASS1_BITS 2/1 with per-precision const-specialized islow kernels
  (jpegIdctIslow/jpegIdctIslow12, mirroring C's per-precision compile —
  variable shifts measurably slowed 8-bit decode) and hoisted
  per-invocation context in the scaled/ifast/float kernels
  (jdct.bindIdctPrecision, bound by the jddctmgr wrappers before every
  kernel call, never at init — interleaved 8/12-bit decompress objects
  must not corrupt each other); jdcolor/jdmerge tables sized
  maxSample+1 centered at 2048; jquant1/jquant2 parameterized (histogram
  shifts precision-5/6/5, error-limit STEPSIZE (max+1)/16, colorindex
  pads, MAXNUMCOLORS 4096).  Encode: jchuff maxCoefBits =
  dataPrecision+2 (WorkingState.dataPrecision was never set from cinfo —
  latent bug that also broke 12-bit transcode); 12-bit quantization
  bypasses the 8-bit reciprocal tables entirely (C compiles them
  8-bit-only; plain divisors quantval<<3 + rounded division); fdct
  PASS1_BITS 1 via jpegFdctIslow12; jccolor runtime table offsets with
  per-precision converter bodies (8-bit keeps compile-time offsets and no
  RANGE_LIMIT mask, 12-bit masks inputs &0xFFF as C does); jcmaster's
  silent optimize_coding forcing for 12-bit Huffman with empty/Annex-K
  tables and the Ah/Al<=13 progressive-script bound were already ported.
- Hostile-input parity: a lossy SOF precision other than 8/12 raises
  JpegError "Unsupported JPEG data precision N" at jpegReadHeader time,
  as C (jdinput.c initial_setup).  Fixing this surfaced a repo-wide
  latent bug: ~67 errexit/warnms call sites passed the error *manager*
  where the error macros expect the codec object, crashing with
  NoSuchMethodError instead of raising JpegError on every such error
  path (incl. transupp's bad-crop-spec errors); all swept.
- Excluded from the bit-exactness guarantee: `-dct float` at 12-bit
  differs from the C reference by <=1 LSB on a handful of samples (the
  port computes in float64, C's FAST_FLOAT is float32; jidctflt.c itself
  disclaims cross-machine reproducibility).  8-bit float decode is
  byte-identical.  The float range-limit model was fixed along the way
  (it modeled the post-IDCT table; the float kernels index the BASE
  table, so undershoot wrapped to bright values instead of clamping
  to 0 — pre-existing at 8-bit, invisible because no float battery case
  existed).
- Performance re-verified vs pre-12-bit HEAD (AOT A/B, same binary
  inputs): decode equal or slightly faster, encode equal after the
  per-precision specializations (the first cut cost ~4% encode / ~2%
  decode via runtime offsets and variable shifts in hot loops).
- Tooling gotchas: Homebrew djpeg 3.1.4.1 (build 20260327) DROPPED the
  `-precision` switch (cjpeg kept it); shadow-recovery refs need a djpeg
  built from the in-repo 3.2.0 tree.  12-bit PNM I/O is 2-byte
  big-endian, maxval 4095 (all dec tools now maxval-aware).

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

## Verified working — CMYK / YCCK (decode + encode, battery now 255 tests)

- cjpeg/djpeg cannot create 4-component input, so verification pairs
  `tool/cmyk.dart` (deterministic in-code CMYK image; enc / raw-dump dec /
  djpeg-style decppm modes) with `tool/ccmyk.c`, a C reference driver
  built on the no-SIMD 3.2.0 static lib.  Byte-identical both directions
  across the matrix: CMYK (Adobe transform 0) and YCCK (transform 2, with
  chroma subsampling), qualities 10..95, progressive, arithmetic,
  optimize, restarts, odd dims, N/8 scaled decode, at 8- AND 12-bit.
  djpeg-PPM parity (wrppm's put_cmyk cmyk→rgb double math) and jpegtran
  transform parity (incl. -progressive re-encode of a CMYK file) hold and
  run in the battery with PATH tools only.
- One real bug found: `jpegSimpleProgression`'s generic (non-YCbCr)
  script — the branch every 4-component progressive encode takes — was
  broken: the C fill_scans/fill_dc_scans helpers advance a scan-info
  pointer, and the Dart port's "advance" was a no-op self-assignment, so
  only one script entry per group was written and validate_script died on
  the empty remainder ("Too many color components: 0").  Rewritten
  index-style; also reachable via `jpegtran -progressive` on any CMYK
  file (now byte-identical to jpegtran).

## Verified working — compression (byte-identical to cjpeg output)

- Baseline: qualities 10..100, gray/444/422/440/420, odd dimensions,
  `-baseline` quant clamping, restart intervals (rows and blocks),
  Huffman optimization (`-optimize`)
- Progressive (`jpegSimpleProgression` + per-scan optimized tables)
- Custom scan scripts (`scan_info`, byte-identical vs cjpeg `-scans`;
  battery now 243 tests): `tool/enc.dart -scans <file>` ports rdswitch.c
  read_scan_script (free-format text, '#' comments, punctuation
  separators; applied after -progressive so scripts override it, as in
  cjpeg).  Covered: sequential non-interleaved multi-scan (plain,
  -optimize, -restart, -arithmetic, 12-bit), wizard-style progressive
  (spectral selection + successive approximation, 8- and 12-bit incl.
  Al up to 12), lossless multi-scan scripts (predictor/Pt entries, 8- and
  16-bit), decode of every generated file bit-exact vs djpeg, and
  invalid-script error parity ("Invalid progressive/lossless parameters
  at scan script entry N", incl. the Al>10 script that is invalid at
  8-bit but valid and byte-identical at 12-bit).  Exercising this
  surfaced three latent bugs, all fixed: the jchuff ENCODER cached its
  working state (incl. destination position) across scans, so the second
  scan of a multi-scan sequential file overwrote its own just-written
  DHT/SOS markers with entropy data (state now re-captured per scan;
  progressive/lossless coders already re-synced); the jdhuff DECODER
  built derived Huffman tables once at init instead of per scan as C's
  start_pass does, crashing on DHT segments that arrive between scans
  (now per-scan with C's JERR_NO_HUFF_TABLE check, also enabling
  mid-file table redefinition); and jddiffct's consumeData (the lossless
  whole-image-buffer input path, needed by multi-scan lossless) held an
  invalid List cast that threw the moment the path was first exercised.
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
inlining it into the five MCU routines (large, low value).

4. Profile-guided pass (2026-07-14, VM-service CPU samples on the real
   pipelines; all steps re-verified bit-exact — full battery plus the
   236-case ext/565 C-driver matrix).  Fixes, in impact order:
   `decompress_onepass` rebuilt its IDCT output-row view PER BLOCK
   (now per block row) and zeroed MCU buffers element-wise through a
   nullable field (now a typed `setRange` from a zero block = memmove;
   `fillRange` on typed lists is a generic element loop — avoid it in
   hot paths); jdhuff's `decode_mcu` zeroed every block redundantly (C
   parity: the coefficient controller pre-zeroes, the entropy decoder
   stores only nonzero coefficients — removed); `jpegNaturalOrder` is a
   lazily-initialized top-level `final`, so every read in the
   per-coefficient loops paid an init check — hoisted to a local in all
   twelve hot entropy routines (jdhuff/jdphuff/jchuff/jcphuff/jdarith/
   jcarith); `sublist(0)`-style shallow copies in the per-row paths
   (sep_upsample, merged_1v_upsample, fullsize_upsample) skipped when
   the offset is 0.  A/B on the same AOT binaries (768x1024 baseline
   q90 420 / 1632x1224 progressive 420, synthetic): baseline decode
   16.4 -> 12.8 ms u8 (-22%), 21.9 -> 18.6 ms List rows (-15%);
   progressive decode 51.3 -> 46.2 ms (-10%); encode q85 23.3 -> 22.0
   ms (-6%).  Calibration: a no-SIMD Release djpeg-static decodes the
   same baseline file in ~15 ms of wall time (incl. PPM write) vs our
   12.8 ms decode loop — the scalar port is at scalar-C parity, and
   the remaining ~3x vs stock djpeg is NEON SIMD, which pure Dart
   cannot express.  Profiling recipe: run the pipeline under
   `dart --enable-vm-service --profiler --profile-period=250`, pull
   `getCpuSamples` over the service websocket, tally exclusive ticks
   (the VM inlines single-target closure calls, so upsample/color
   convert samples attribute to sep_upsample — read profiles
   accordingly).

Anything further is diminishing returns; each step must be re-verified
against the batteries (see `tool/dec_all.dart` and the battery workflow
below).

## Verified working — extended pixel formats / RGB565 (battery now 295 tests)

- djpeg/cjpeg cannot exercise the `JCS_EXT_*` spaces or RGB565, so
  verification pairs `tool/ext.dart` with `tool/cext.c` (C reference
  driver on the no-SIMD 3.2.0 static lib, same pattern as ccmyk.c): given
  the same arguments both produce byte-identical raw dumps (dec) and
  JPEGs (enc).  236-case matrix, all byte-identical: every EXT_* space
  plus RGB565 and plain RGB, decoded from YCbCr 420/422/440/444, gray,
  and RGB-colorspace sources (even and odd dims, progressive), through
  both the fancy path (jdcolor converters) and the merged path
  (`-nosmooth`, h2v2 incl. spare-row reads and h2v1), RGB565 with dither
  none/ordered/fs (default), multi-row reads (rows 2/3, exercising the
  dither-state carry and the non-spare merged path), N/8 scaling, and
  8/12-bit for the EXT spaces (12-bit alpha/X fill = 4095); encode from
  every EXT_* layout incl. gray/RGB target colorspaces, 12-bit,
  progressive/arithmetic/optimize.
- Real gap fixed: `jdmerge.dart` mapped every extended format to the
  plain-RGB routine (byte orderings other than RGB were wrong in the
  merged path, no alpha fill) and had no RGB565 merged routines at all;
  jdmrgext.c is now ported per-format and jdmrg565.c in full (h2v1/h2v2,
  plain + ordered-dither incl. the per-row d0/d1 matrix rows), and the
  2v control routine copies the spare row as `output_width * 2` bytes for
  RGB565 as C does.  jdcolor.dart's ext/565 converters and jccolor.dart's
  ext input converters were already complete and are now verified.
- RGB565 12-bit is excluded: C compiles jdcol565.c at 12-bit but the
  packing macros are only meaningful for 8-bit samples (the TurboJPEG API
  gates RGB565 to 8-bit); the port mirrors C's structure and is verified
  at 8-bit only.
- In-tree battery (PATH tools only): ext decode == djpeg's plain
  RGB/gray PNM re-ordered with maxval alpha/X fill, non-dithered RGB565
  == the same pixels packed 5-6-5 LE (fancy + merged, gray/RGB sources,
  12-bit incl. merged); ext encode with garbage in the alpha/X slots ==
  cjpeg's byte-identical output for the plain-RGB equivalent (all 10
  layouts, gray/RGB targets, 12-bit).  Dithered RGB565 has no
  djpeg-derivable reference and stays with the C-driver battery.

## Verified working — input smoothing

- Byte-identical to `cjpeg -smooth` across factors 1..100,
  420/444/422/440/411/gray, odd dims, progressive/optimize — 56 cases.
  Fixing it required porting C's context-row "fake buffer" wraparound in
  jcprepct and the ascending-column recurrence in
  fullsize_smooth_downsample; `tool/enc.dart` gained `-smooth N`.

No known feature gaps remain: every feature area is verified against the
native tools or a C reference driver (see the sections above).

## Notes / infrastructure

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
  -bufimage/-bufinc/-limit modes),
  `ext.dart` (extended-format/RGB565 driver; pairs with `cext.c`, the C
  reference driver built like ccmyk.c against the no-SIMD static lib).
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
