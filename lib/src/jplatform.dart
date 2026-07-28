/*
 * jplatform.dart
 *
 * Runtime platform capability check for the Dart port.
 *
 * The port relies on Dart's native 64-bit integer semantics: signed
 * arithmetic right shifts in the fixed-point DCT and color-conversion tables,
 * shift distances of 32 and above in the reciprocal quantizer, and Int64List
 * for the quantization divisors. The Dart VM and dart2wasm provide all of
 * that; dart2js does not, because on the web `int` is a JavaScript double and
 * the bitwise operators are defined on unsigned 32-bit values.
 *
 * Without this check the failures are silent or baffling: `Int64List not
 * supported on the web` from deep inside the encoder, or a RangeError with a
 * 2^32-biased index from the YCbCr->RGB converter.
 *
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 */

/// True when compiled to JavaScript (dart2js), where `int` is a double and
/// the bitwise operators work on unsigned 32-bit values.
///
/// False on the Dart VM and on dart2wasm, both of which have true 64-bit
/// integers. This is a compile-time constant, so the guard below costs
/// nothing off-web — the branch is folded away.
const bool isJavaScriptRuntime = identical(1, 1.0);

/// Thrown when the library is used on a runtime that cannot support it.
///
/// Currently this means a JavaScript (dart2js) build. Note that
/// `flutter build web --wasm` still emits a JavaScript fallback bundle
/// alongside the WebAssembly one, and browsers without WebAssembly garbage
/// collection load that fallback — so a correctly built app can still land
/// here on an old browser.
class JpegUnsupportedRuntimeError extends UnsupportedError {
  JpegUnsupportedRuntimeError()
    : super(
        'libjpeg_turbo_dart requires 64-bit integers and cannot run when '
        'compiled to JavaScript.\n'
        'The port depends on signed arithmetic right shifts, shift distances '
        'of 32 and above, and Int64List; dart2js provides none of these '
        '(its int is a double with unsigned 32-bit bitwise operators).\n'
        'On the web, build for WebAssembly instead: '
        '`flutter build web --wasm`.\n'
        'Note that --wasm also emits a JavaScript fallback, which browsers '
        'without WasmGC will load; the package needs a WasmGC-capable browser '
        '(Chrome 119+, Firefox 120+, Safari 18.2+).',
      );
}

/// Throw if the current runtime cannot support the library.
///
/// Called from [jpegCreateCompress] and [jpegCreateDecompress], which every
/// compression, decompression, and transform path goes through.
void checkRuntimeSupported() {
  if (isJavaScriptRuntime) {
    throw JpegUnsupportedRuntimeError();
  }
}
