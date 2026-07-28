/*
 * libjpeg_turbo_dart.dart
 *
 * Main library export file for the Dart port of libjpeg-turbo.
 *
 * Copyright (C) 2009-2026 D. R. Commander
 * Copyright (C) 1991-2020 Thomas G. Lane, Guido Vollbeding
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 *
 * This software is based in part on the work of the Independent JPEG Group.
 */

/// A pure-Dart port of libjpeg-turbo 3.2.0: JPEG decode, encode, and lossless
/// transforms, with output verified byte-for-byte against the C library.
///
/// The API transliterates the libjpeg C API, so the call sequences match:
/// [jpegCreateDecompress], [jpegReadHeader], [jpegStartDecompress],
/// [jpegReadScanlines], and so on. See the README for worked examples.
///
/// ## Platform support
///
/// Android, iOS, Windows, macOS, Linux — and **web via WebAssembly only**.
///
/// The port relies on 64-bit integer semantics: signed arithmetic right
/// shifts in the fixed-point DCT and color tables, shift distances of 32 and
/// above in the reciprocal quantizer, and `Int64List` for the quantization
/// divisors. The Dart VM and `dart2wasm` provide all of that. `dart2js` does
/// not — when Dart is compiled to JavaScript an `int` is a double and the
/// bitwise operators are defined on unsigned 32-bit values.
///
/// So on the web, build with `flutter build web --wasm`, and expect to need
/// a browser with WebAssembly garbage collection (Chrome 119+, Firefox 120+,
/// Safari 18.2+). Under WebAssembly the output is byte-identical to native.
///
/// Note that `--wasm` also emits a JavaScript fallback bundle, which older
/// browsers load. On that bundle [jpegCreateCompress] and
/// [jpegCreateDecompress] throw [JpegUnsupportedRuntimeError] immediately,
/// rather than producing corrupt output further down the pipeline. Use
/// [isJavaScriptRuntime] to branch before that point.
library;

// Core configuration and types — these are the primary public API
export 'src/jplatform.dart';
export 'src/jconfig.dart' hide cLosslessSupported, dLosslessSupported;
export 'src/jmorecfg.dart' hide rightShift;
export 'src/jpeglib.dart' hide JpegErrorMgr;
export 'src/jerror.dart';
export 'src/jutils.dart';
export 'src/jmemmgr.dart';
export 'src/jmem_dest.dart';
export 'src/jmem_src.dart';
export 'src/jstream_src.dart';
export 'src/jcomapi.dart';
export 'src/jpegapicomp.dart';

// DCT/IDCT
export 'src/jdct.dart' hide dctSize, dctSize2, rightShift;
export 'src/jfdct_islow.dart';
export 'src/jfdct_ifast.dart';
export 'src/jfdct_float.dart';
export 'src/jidct_islow.dart';
export 'src/jidct_ifast.dart';
export 'src/jidct_float.dart';
export 'src/jidct_red.dart';

// Huffman coding
export 'src/jhuff_common.dart';
export 'src/jstdhuff.dart';
export 'src/jchuff.dart';
export 'src/jdhuff.dart';

// Arithmetic coding
export 'src/jaricom.dart';
export 'src/jcarith.dart'
    hide
        encodeMcuDcFirst,
        encodeMcuAcFirst,
        encodeMcuDcRefine,
        encodeMcuAcRefine;
export 'src/jdarith.dart'
    hide
        decodeMcuDcFirst,
        decodeMcuAcFirst,
        decodeMcuDcRefine,
        decodeMcuAcRefine;

// Color conversion
export 'src/jccolor.dart'
    hide rgbRgbConvert, rgbGrayConvert, fix, nullConvert, grayscaleConvert;
export 'src/jdcolor.dart'
    hide rgbRgbConvert, rgbGrayConvert, nullConvert, grayscaleConvert;

// Sampling
export 'src/jcsample.dart';
export 'src/jdsample.dart';

// Compression pipeline
export 'src/jcapimin.dart'
    hide jpegDestroyCompress, jpegAbortCompress, jpegCopyCriticalParameters;
export 'src/jcapistd.dart';
export 'src/jcparam.dart';
export 'src/jcinit.dart';
export 'src/jcmaster.dart';
export 'src/jcmarker.dart';
export 'src/jccoefct.dart';
export 'src/jcdctmgr.dart';
export 'src/jcmainct.dart';
export 'src/jcprepct.dart';
export 'src/jcphuff.dart'
    hide
        encodeMcuDcFirst,
        encodeMcuAcFirst,
        encodeMcuDcRefine,
        encodeMcuAcRefine;
export 'src/jclhuff.dart';
export 'src/jcdiffct.dart';
// jpegCopyCriticalParameters is exported from here, not from jcapimin.dart:
// this is the signature the C library publishes in jctrans.c
// (srcinfo, dstinfo), and the lossless transform workflow needs it.
export 'src/jctrans.dart' hide jpegSuppressTables;
export 'src/jcicc.dart';

// Decompression pipeline
export 'src/jdapimin.dart'
    hide jpegDestroyDecompress, jpegAbortDecompress, jpegSaveMarkers;
export 'src/jdapistd.dart';
export 'src/jdmaster.dart';
export 'src/jdmarker.dart';
export 'src/jdcoefct.dart' hide startInputPass, startOutputPass;
export 'src/jddctmgr.dart' hide InverseDctMethod;
export 'src/jdmainct.dart';
export 'src/jdpostct.dart';
export 'src/jdmerge.dart';
export 'src/jdphuff.dart'
    hide decodeMcuDcFirst, decodeMcuAcFirst, decodeMcuDcRefine, processRestart;
export 'src/jdlhuff.dart';
export 'src/jddiffct.dart'
    hide startInputPass, startOutputPass, processRestart, consumeData;
export 'src/jdtrans.dart';
export 'src/jdicc.dart';
export 'src/jquant1.dart';
export 'src/jquant2.dart';

// Transform support
export 'src/transupp.dart' hide jpegWriteMarker;

// TurboJPEG API
export 'src/turbojpeg.dart';
export 'src/tjutil.dart';
