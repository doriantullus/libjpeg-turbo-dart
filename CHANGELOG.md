# Changelog

## 1.1.0

- Web platform support (WebAssembly). The library no longer imports
  `dart:io`; the diagnostic sink used by `output_message` is selected by
  conditional import, so messages still go to stderr natively and to the
  console on the web. Previously every warning and every fatal error threw
  `UnsupportedError` on the web, masking the underlying `JpegError`.
- Verified under `dart2wasm`: encode/decode output is byte-identical to the
  native VM. Flutter web apps must be built with `--wasm`.
- **Not supported on `dart2js`.** JavaScript compiles `int` bitwise/shift
  operators to unsigned 32-bit and does not implement `Int64List`, which
  the fixed-point DCT/color math and the reciprocal quantizer both rely on.
  Note that `flutter build web --wasm` still emits a JavaScript fallback
  that browsers without WasmGC will load.
- `jpegCopyCriticalParameters(srcinfo, dstinfo)` is now exported. It was
  previously hidden from the public API because a same-named helper in
  `jcapimin.dart` takes its arguments in the opposite order; the exported one
  is the signature the C library publishes in jctrans.c. Without it the
  lossless transform workflow could not be driven from the public API at all.
- Added `example/`: an in-memory encode/decode round trip that also runs on
  the web, a `djpeg`-style decode to PPM, and a `jpegtran`-style lossless
  rotate (verified byte-identical to `jpegtran -rotate 90 -trim -copy all`).
- `jpegCreateCompress` and `jpegCreateDecompress` now throw
  `JpegUnsupportedRuntimeError` immediately on a JavaScript build, instead
  of failing later with `Int64List not supported on the web` or a
  `RangeError` from the color converter. The new `isJavaScriptRuntime`
  constant lets callers branch before that point; both are exported.

## 1.0.0

Initial release: a pure-Dart port of libjpeg-turbo 3.2.0.

- JPEG decompression: baseline, progressive, arithmetic-coded, and
  lossless; 8/12-bit lossy and 2–16-bit lossless precision; restart
  markers; truncated/corrupt-stream best-effort decoding; N/8 scaled
  decoding; fancy and merged upsampling; 1-pass/2-pass color
  quantization with external colormaps; grayscale/RGB/CMYK/YCCK/RGB565
  and extended pixel format output; partial decompression (skip/crop);
  buffered-image mode; suspending streaming input; ICC extraction.
- JPEG compression: baseline, progressive, arithmetic, and lossless;
  optimized Huffman tables; custom scan scripts; restart intervals;
  input smoothing; CMYK/YCCK and extended pixel format input; ICC
  embedding.
- Lossless transforms (jpegtran parity): rotate, flip, transpose,
  transverse, crop, wipe, drop, roll, grayscale, marker copying.
- All of the above cross-validated byte-for-byte against the native
  djpeg/cjpeg/jpegtran tools and C reference drivers built from the
  libjpeg-turbo 3.2.0 sources; the test suite skips itself cleanly when
  the native tools are not installed.
