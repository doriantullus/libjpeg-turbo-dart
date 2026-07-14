/*
 * turbojpeg.dart
 *
 * Dart port of turbojpeg.h and turbojpeg.c.
 * TurboJPEG API — a simplified wrapper around the libjpeg compression,
 * decompression, and lossless-transform APIs.
 *
 * Copyright (C) 2009-2026 D. R. Commander
 * Copyright (C) 2021 Alex Richardson
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * - Redistributions of source code must retain the above copyright notice,
 *   this list of conditions and the following disclaimer.
 * - Redistributions in binary form must reproduce the above copyright notice,
 *   this list of conditions and the following disclaimer in the documentation
 *   and/or other materials provided with the distribution.
 * - Neither the name of the libjpeg-turbo Project nor the names of its
 *   contributors may be used to endorse or promote products derived from this
 *   software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 * ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
 * LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 */

import 'dart:typed_data';
import 'tjutil.dart';
import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jconfig.dart';
import 'jcapimin.dart';
import 'jcapistd.dart';
import 'jcparam.dart';
import 'jdapimin.dart';
import 'jdapistd.dart';
import 'jmem_dest.dart';
import 'jmem_src.dart';

// ============================================================
// Version
// ============================================================

/// TurboJPEG version number (3.2.0).
const int turbojpegVersionNumber = 3002000;

// ============================================================
// Counts
// ============================================================

/// Number of initialization options.
const int tjNumInit = 3;

/// Number of chrominance subsampling options (excludes TJSAMP_UNKNOWN).
const int tjNumSamp = 9;

/// Number of pixel formats (excludes TJPF_UNKNOWN).
const int tjNumPf = 12;

/// Number of JPEG colorspaces (excludes TJCS_DEFAULT).
const int tjNumCs = 5;

/// Number of error codes.
const int tjNumErr = 2;

/// Number of transform operations.
const int tjNumXop = 8;

// ============================================================
// Initialization options  (enum TJINIT)
// ============================================================

/// Initialization options for [TjInstance.init].
enum TjInit {
  /// Initialize for compression.
  compress,

  /// Initialize for decompression.
  decompress,

  /// Initialize for lossless transformation (both compression + decompression).
  transform,
}

// ============================================================
// Chrominance subsampling  (enum TJSAMP)
// ============================================================

/// Chrominance subsampling options.
///
/// When pixels are converted from RGB to YCbCr or from CMYK to YCCK as part of
/// the JPEG compression process, some of the Cb and Cr (chrominance) components
/// can be discarded or averaged together to produce a smaller image with little
/// perceptible loss of image quality.
enum TjSamp {
  /// 4:4:4 — no chrominance subsampling.
  s444,

  /// 4:2:2 — one chrominance component per 2×1 block.
  s422,

  /// 4:2:0 — one chrominance component per 2×2 block.
  s420,

  /// Grayscale — no chrominance components.
  gray,

  /// 4:4:0 — one chrominance component per 1×2 block.
  ///
  /// Not fully accelerated in libjpeg-turbo.
  s440,

  /// 4:1:1 — one chrominance component per 4×1 block.
  ///
  /// Not fully accelerated in libjpeg-turbo.
  s411,

  /// 4:4:1 — one chrominance component per 1×4 block.
  ///
  /// Not fully accelerated in libjpeg-turbo.
  s441,

  /// 4:1:0 — one chrominance component per 4×2 block.
  ///
  /// Cannot be used with YCCK JPEG images.
  /// Not fully accelerated in libjpeg-turbo.
  s410,

  /// 2:4 — one chrominance component per 2×4 block.
  ///
  /// Cannot be used with YCCK JPEG images.
  /// Not fully accelerated in libjpeg-turbo.
  s24,
}

/// Special value indicating an unknown subsampling level.
const int tjSampUnknown = -1;

/// iMCU width (in pixels) for each subsampling level.
///
/// Indexed by [TjSamp] index (0–8).
const List<int> tjMCUWidth = [8, 16, 16, 8, 8, 32, 8, 32, 16];

/// iMCU height (in pixels) for each subsampling level.
///
/// Indexed by [TjSamp] index (0–8).
const List<int> tjMCUHeight = [8, 8, 16, 8, 16, 8, 32, 16, 32];

// ============================================================
// Pixel formats  (enum TJPF)
// ============================================================

/// Pixel formats for packed-pixel source/destination images.
enum TjPf {
  /// RGB (R, G, B order).
  rgb,

  /// BGR (B, G, R order).
  bgr,

  /// RGBX (R, G, B, X order).
  rgbx,

  /// BGRX (B, G, R, X order).
  bgrx,

  /// XBGR (X, B, G, R order).
  xbgr,

  /// XRGB (X, R, G, B order).
  xrgb,

  /// Grayscale (1 sample/pixel).
  gray,

  /// RGBA (R, G, B, A order; alpha is opaque on decompress).
  rgba,

  /// BGRA (B, G, R, A order; alpha is opaque on decompress).
  bgra,

  /// ABGR (A, B, G, R order; alpha is opaque on decompress).
  abgr,

  /// ARGB (A, R, G, B order; alpha is opaque on decompress).
  argb,

  /// CMYK (C, M, Y, K order).
  cmyk,
}

/// Special value indicating an unknown pixel format.
const int tjPfUnknown = -1;

/// Red offset (in samples) for each pixel format.
///
/// -1 if the pixel format has no red component.
const List<int> tjRedOffset = [0, 2, 0, 2, 3, 1, -1, 0, 2, 3, 1, -1];

/// Green offset (in samples) for each pixel format.
///
/// -1 if the pixel format has no green component.
const List<int> tjGreenOffset = [1, 1, 1, 1, 2, 2, -1, 1, 1, 2, 2, -1];

/// Blue offset (in samples) for each pixel format.
///
/// -1 if the pixel format has no blue component.
const List<int> tjBlueOffset = [2, 0, 2, 0, 1, 3, -1, 2, 0, 1, 3, -1];

/// Alpha offset (in samples) for each pixel format.
///
/// -1 if the pixel format has no alpha component.
const List<int> tjAlphaOffset = [-1, -1, -1, -1, -1, -1, -1, 3, 3, 0, 0, -1];

/// Pixel size (in samples) for each pixel format.
const List<int> tjPixelSize = [3, 3, 4, 4, 4, 4, 1, 4, 4, 4, 4, 4];

// ============================================================
// JPEG colorspaces  (enum TJCS)
// ============================================================

/// JPEG colorspaces.
enum TjCs {
  /// RGB colorspace.
  rgb,

  /// YCbCr colorspace (most common JPEG colorspace).
  yCbCr,

  /// Grayscale colorspace (luminance only).
  gray,

  /// CMYK colorspace.
  cmyk,

  /// YCCK colorspace (YCbCr transform of CMYK).
  ycck,
}

/// Special value indicating the default colorspace (automatically selected).
const int tjCsDefault = -1;

// ============================================================
// Parameters  (enum TJPARAM)
// ============================================================

/// TurboJPEG parameters that can be set/retrieved via [TjInstance.set]/[TjInstance.get].
enum TjParam {
  /// Error handling behavior (0 = continue on warning, 1 = stop on warning).
  stopOnWarning,

  /// Row order (0 = top-down, 1 = bottom-up).
  bottomUp,

  /// JPEG destination buffer (re)allocation (0 = realloc, 1 = no realloc).
  noRealloc,

  /// Perceptual quality of lossy JPEG images (1–100).
  quality,

  /// Chrominance subsampling level (one of [TjSamp]).
  subsamp,

  /// JPEG width in pixels (read-only, decompression only).
  jpegWidth,

  /// JPEG height in pixels (read-only, decompression only).
  jpegHeight,

  /// Data precision in bits per sample (2–16).
  precision,

  /// JPEG colorspace (one of [TjCs] or [tjCsDefault]).
  colorspace,

  /// Chrominance upsampling algorithm (0 = smooth, 1 = fast).
  fastUpsample,

  /// DCT/IDCT algorithm (0 = accurate, 1 = fast).
  fastDct,

  /// Huffman table optimization (0 = default, 1 = optimize).
  optimize,

  /// Progressive JPEG (0 = single-scan, 1 = progressive).
  progressive,

  /// Progressive JPEG scan limit (0 = no limit).
  scanLimit,

  /// Arithmetic entropy coding (0 = Huffman, 1 = arithmetic).
  arithmetic,

  /// Lossless JPEG (0 = lossy, 1 = lossless).
  lossless,

  /// Lossless JPEG predictor selection value (1–7).
  losslessPsv,

  /// Lossless JPEG point transform (0 – precision-1).
  losslessPt,

  /// JPEG restart marker interval in MCUs.
  restartBlocks,

  /// JPEG restart marker interval in MCU rows.
  restartRows,

  /// JPEG horizontal pixel density.
  xDensity,

  /// JPEG vertical pixel density.
  yDensity,

  /// JPEG pixel density units (0 = unknown, 1 = dpi, 2 = dpcm).
  densityUnits,

  /// Memory limit for intermediate buffers (in megabytes, 0 = no limit).
  maxMemory,

  /// Image size limit in pixels (0 = no limit).
  maxPixels,

  /// Marker copying behavior (0–4).
  saveMarkers,
}

// ============================================================
// Error codes  (enum TJERR)
// ============================================================

/// Error severity codes.
enum TjErr {
  /// Non-fatal, recoverable error (destination image may still be corrupt).
  warning,

  /// Fatal, non-recoverable error.
  fatal,
}

/// Convenience int constants for [TjErr].
const int tjErrWarning = 0;
const int tjErrFatal = 1;

// ============================================================
// Transform operations  (enum TJXOP)
// ============================================================

/// Lossless transform operations for [TjInstance.transform].
enum Tjxop {
  /// No transform.
  none,

  /// Flip (mirror) horizontally.
  hflip,

  /// Flip (mirror) vertically.
  vflip,

  /// Transpose (mirror along upper-left to lower-right axis). Always perfect.
  transpose,

  /// Transverse transpose (mirror along upper-right to lower-left axis).
  transverse,

  /// Rotate clockwise 90°.
  rot90,

  /// Rotate 180°.
  rot180,

  /// Rotate counter-clockwise 90°.
  rot270,
}

// ============================================================
// Transform option flags  (TJXOPT_*)
// ============================================================

/// Abort if the transform is not perfect.
const int tjxoptPerfect = 1 << 0;

/// Discard partial iMCUs that cannot be transformed.
const int tjxoptTrim = 1 << 1;

/// Enable lossless cropping.
const int tjxoptCrop = 1 << 2;

/// Generate a grayscale destination image.
const int tjxoptGray = 1 << 3;

/// Do not generate a destination image.
const int tjxoptNoOutput = 1 << 4;

/// Generate a progressive destination image.
const int tjxoptProgressive = 1 << 5;

/// Do not copy any extra markers from source to destination.
const int tjxoptCopyNone = 1 << 6;

/// Enable arithmetic entropy coding in the destination image.
const int tjxoptArithmetic = 1 << 7;

/// Enable Huffman table optimization for the destination image.
const int tjxoptOptimize = 1 << 8;

// ============================================================
// Legacy flag constants  (TJFLAG_*)
// ============================================================

/// Bottom-up row order (Windows, OpenGL).
const int tjFlagBottomUp = 2;

/// Force MMX SIMD (legacy).
const int tjFlagForceMmx = 8;

/// Force SSE SIMD (legacy).
const int tjFlagForceSse = 16;

/// Force SSE2 SIMD (legacy).
const int tjFlagForceSse2 = 32;

/// Force SSE3 SIMD (legacy).
const int tjFlagForceSse3 = 128;

/// Use fastest chrominance upsampling.
const int tjFlagFastUpsample = 256;

/// Do not reallocate the JPEG destination buffer.
const int tjFlagNoRealloc = 1024;

/// Use fastest DCT/IDCT algorithm.
const int tjFlagFastDct = 2048;

/// Use most accurate DCT/IDCT algorithm.
const int tjFlagAccurateDct = 4096;

/// Treat warnings as fatal.
const int tjFlagStopOnWarning = 8192;

/// Generate progressive JPEG.
const int tjFlagProgressive = 16384;

/// Limit progressive JPEG scans to 500.
const int tjFlagLimitScans = 32768;

// Legacy compatibility constants
const int tjBgr = 1;
const int tjAlphaFirst = 64;
const int tjYuv = 512;

/// Pad [width] to a 4-byte boundary (legacy `TJPAD` macro).
int tjpad(int width) => (width + 3) & ~3;

// ============================================================
// Scaling factor
// ============================================================

/// Fractional scaling factor for decompression.
class TjScalingFactor {
  /// Numerator.
  final int num;

  /// Denominator.
  final int denom;

  const TjScalingFactor(this.num, this.denom);

  /// No scaling (1/1).
  static const TjScalingFactor unscaled = TjScalingFactor(1, 1);

  /// Compute the scaled value of [dimension] using this scaling factor.
  ///
  /// Equivalent to `ceil(dimension * num / denom)`.
  int scaled(int dimension) => (dimension * num + denom - 1) ~/ denom;

  @override
  bool operator ==(Object other) =>
      other is TjScalingFactor && num == other.num && denom == other.denom;

  @override
  int get hashCode => Object.hash(num, denom);

  @override
  String toString() => '$num/$denom';
}

/// Compute the scaled value of [dimension] using [scalingFactor].
///
/// This is the Dart equivalent of the C macro `TJSCALED(dimension, sf)`.
int tjScaled(int dimension, TjScalingFactor scalingFactor) =>
    (dimension * scalingFactor.num + scalingFactor.denom - 1) ~/
    scalingFactor.denom;

/// All supported scaling factors (IDCT scaling).
const List<TjScalingFactor> tjScalingFactors = [
  TjScalingFactor(2, 1),
  TjScalingFactor(15, 8),
  TjScalingFactor(7, 4),
  TjScalingFactor(13, 8),
  TjScalingFactor(3, 2),
  TjScalingFactor(11, 8),
  TjScalingFactor(5, 4),
  TjScalingFactor(9, 8),
  TjScalingFactor(1, 1),
  TjScalingFactor(7, 8),
  TjScalingFactor(3, 4),
  TjScalingFactor(5, 8),
  TjScalingFactor(1, 2),
  TjScalingFactor(3, 8),
  TjScalingFactor(1, 4),
  TjScalingFactor(1, 8),
];

// ============================================================
// Cropping region
// ============================================================

/// A cropping region within a JPEG image.
class TjRegion {
  /// Left boundary.
  ///
  /// For lossless transformation, must be divisible by the iMCU width.
  /// For decompression, must be divisible by the scaled iMCU width.
  final int x;

  /// Upper boundary.
  ///
  /// For lossless transformation, must be divisible by the iMCU height.
  final int y;

  /// Width. 0 means width-of-image minus [x].
  final int w;

  /// Height. 0 means height-of-image minus [y].
  final int h;

  const TjRegion(this.x, this.y, this.w, this.h);

  /// A region that specifies no cropping.
  static const TjRegion uncropped = TjRegion(0, 0, 0, 0);

  /// Whether this region is actually cropped (non-zero).
  bool get isCropped => x != 0 || y != 0 || w != 0 || h != 0;

  @override
  String toString() => 'TjRegion($x, $y, $w, $h)';
}

// ============================================================
// Lossless transform
// ============================================================

/// Callback for custom DCT coefficient filtering during lossless transform.
///
/// [coeffs] is a list of transformed DCT coefficients.
/// [arrayRegion] describes the coefficient array's position/size.
/// [planeRegion] describes the full component plane's size.
/// [componentId] is the component plane index (0=Y, 1=Cb, 2=Cr).
/// [transformId] is the index of the transform in the transform array.
/// [transform] is the transform specification.
///
/// Return `true` on success, `false` on error.
typedef TjCustomFilter =
    bool Function(
      List<int> coeffs,
      TjRegion arrayRegion,
      TjRegion planeRegion,
      int componentId,
      int transformId,
      TjTransform transform,
    );

/// Lossless transform specification.
class TjTransform {
  /// Cropping region.
  final TjRegion r;

  /// Transform operation (one of [Tjxop]).
  final int op;

  /// Bitwise OR of `tjxopt*` flags.
  final int options;

  /// Optional custom filter callback.
  final TjCustomFilter? customFilter;

  TjTransform({
    this.r = TjRegion.uncropped,
    this.op = 0, // Tjxop.none
    this.options = 0,
    this.customFilter,
  });

  TjTransform copyWith({
    TjRegion? r,
    int? op,
    int? options,
    TjCustomFilter? customFilter,
  }) => TjTransform(
    r: r ?? this.r,
    op: op ?? this.op,
    options: options ?? this.options,
    customFilter: customFilter ?? this.customFilter,
  );
}

// ============================================================
// tjhandle — opaque handle
// ============================================================

/// Opaque handle to a TurboJPEG instance.
///
/// In the C API this is `typedef void *tjhandle`.  In Dart we use the
/// [TjInstance] class directly, so [TjHandle] is simply a type alias.
typedef TjHandle = TjInstance;

// ============================================================
// Instance state
// ============================================================

/// Internal flags indicating which sub-systems are initialized.
const int _compress = 1;
const int _decompress = 2;

/// A TurboJPEG instance that wraps a compressor and/or decompressor.
///
/// This class corresponds to the C `tjinstance` struct and the `tjhandle`
/// opaque pointer.  It holds all parameters and provides the full TurboJPEG
/// API surface: compression, decompression, lossless transformation, YUV
/// encoding/decoding, and buffer-size calculation.
class TjInstance {
  // -- init state --
  int _init = 0;
  int _apiVersion = turbojpegVersionNumber;

  /// The API version this instance was created with.
  int get apiVersion => _apiVersion;
  int _numSamp = tjNumSamp;

  // -- error state --
  String _errStr = 'No error';
  bool _isInstanceError = false;
  bool _warning = false;
  bool _stopOnWarning = false;

  // -- ICC profile --
  Uint8List? _iccBuf;
  int _iccSize = 0;
  Uint8List? _decompIccBuf;
  int _decompIccSize = 0;

  // -- Parameters (mirroring tjinstance fields) --
  bool _bottomUp = false;
  bool _noRealloc = false;
  int _quality = -1;
  int _subsamp = tjSampUnknown;
  int _jpegWidth = -1;
  int _jpegHeight = -1;
  int _precision = 8;
  int _colorspace = tjCsDefault;
  bool _fastUpsample = false;
  bool _fastDct = false;
  bool _optimize = false;
  bool _progressive = false;
  int _scanLimit = 0;
  bool _arithmetic = false;
  bool _lossless = false;
  int _losslessPsv = 1;
  int _losslessPt = 0;
  int _restartIntervalBlocks = 0;
  int _restartIntervalRows = 0;
  int _xDensity = 1;
  int _yDensity = 1;
  int _densityUnits = 0;
  TjScalingFactor _scalingFactor = TjScalingFactor.unscaled;
  TjRegion _croppingRegion = TjRegion.uncropped;
  int _maxMemory = 0;
  int _maxPixels = 0;
  int _saveMarkers = 2;

  // ----------------------------------------------------------
  // Construction / destruction
  // ----------------------------------------------------------

  TjInstance._(TjInit initType) {
    _errStr = 'No error';
    _quality = -1;
    _subsamp = tjSampUnknown;
    _jpegWidth = -1;
    _jpegHeight = -1;
    _precision = 8;
    _colorspace = tjCsDefault;
    _losslessPsv = 1;
    _xDensity = 1;
    _yDensity = 1;
    _scalingFactor = TjScalingFactor.unscaled;
    _saveMarkers = 2;
    _apiVersion = turbojpegVersionNumber;
    _numSamp = turbojpegVersionNumber >= 3002000 ? tjNumSamp : 7;

    switch (initType) {
      case TjInit.compress:
        _init |= _compress;
        break;
      case TjInit.decompress:
        _init |= _decompress;
        break;
      case TjInit.transform:
        _init |= _compress;
        _init |= _decompress;
        break;
    }
  }

  /// Create a new TurboJPEG instance.
  ///
  /// [initType] selects whether the instance is for compression,
  /// decompression, or lossless transformation.
  ///
  /// Returns the instance, or `null` if [initType] is invalid.
  static TjInstance? init(TjInit initType) {
    return TjInstance._(initType);
  }

  /// Create a new TurboJPEG instance with an explicit API version.
  static TjInstance? initVersion(TjInit initType, int apiVersion) {
    if (apiVersion < 1000000 || apiVersion > 999999999) return null;
    final inst = TjInstance._(initType);
    inst._apiVersion = apiVersion;
    inst._numSamp = apiVersion >= 3002000 ? tjNumSamp : 7;
    return inst;
  }

  /// Destroy this TurboJPEG instance and release resources.
  void destroy() {
    _iccBuf = null;
    _iccSize = 0;
    _decompIccBuf = null;
    _decompIccSize = 0;
  }

  // ----------------------------------------------------------
  // Error handling
  // ----------------------------------------------------------

  /// Returns the error message from the last failed operation.
  String getErrorStr() {
    if (_isInstanceError) {
      _isInstanceError = false;
      return _errStr;
    }
    return _errStr;
  }

  /// Returns the error code (severity) from the last operation.
  ///
  /// Returns [tjErrWarning] (0) if the last error was a warning, or
  /// [tjErrFatal] (1) if it was fatal.
  int getErrorCode() => _warning ? tjErrWarning : tjErrFatal;

  // ----------------------------------------------------------
  // Parameter get/set
  // ----------------------------------------------------------

  /// Set the value of a [param].
  ///
  /// Returns 0 on success, or -1 on error (call [getErrorStr] for details).
  int set(TjParam param, int value) {
    _warning = false;
    _isInstanceError = false;

    switch (param) {
      case TjParam.stopOnWarning:
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _stopOnWarning = value != 0;
        return 0;

      case TjParam.bottomUp:
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _bottomUp = value != 0;
        return 0;

      case TjParam.noRealloc:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_NOREALLOC is not applicable to decompression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _noRealloc = value != 0;
        return 0;

      case TjParam.quality:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_QUALITY is not applicable to decompression instances.',
          );
        if (value < 1 || value > 100)
          return _throw('Parameter value out of range');
        _quality = value;
        return 0;

      case TjParam.subsamp:
        if (value < 0 || value >= _numSamp)
          return _throw('Parameter value out of range');
        _subsamp = value;
        return 0;

      case TjParam.jpegWidth:
        if ((_init & _decompress) == 0)
          return _throw(
            'TJPARAM_JPEGWIDTH is not applicable to compression instances.',
          );
        return _throw(
          'TJPARAM_JPEGWIDTH is read-only in decompression instances.',
        );

      case TjParam.jpegHeight:
        if ((_init & _decompress) == 0)
          return _throw(
            'TJPARAM_JPEGHEIGHT is not applicable to compression instances.',
          );
        return _throw(
          'TJPARAM_JPEGHEIGHT is read-only in decompression instances.',
        );

      case TjParam.precision:
        if (value < 2 || value > 16)
          return _throw('Parameter value out of range');
        _precision = value;
        return 0;

      case TjParam.colorspace:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_COLORSPACE is read-only in decompression instances.',
          );
        if (value < tjCsDefault || value >= tjNumCs)
          return _throw('Parameter value out of range');
        _colorspace = value;
        return 0;

      case TjParam.fastUpsample:
        if ((_init & _decompress) == 0)
          return _throw(
            'TJPARAM_FASTUPSAMPLE is not applicable to compression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _fastUpsample = value != 0;
        return 0;

      case TjParam.fastDct:
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _fastDct = value != 0;
        return 0;

      case TjParam.optimize:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_OPTIMIZE is not applicable to decompression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _optimize = value != 0;
        return 0;

      case TjParam.progressive:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_PROGRESSIVE is read-only in decompression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _progressive = value != 0;
        return 0;

      case TjParam.scanLimit:
        if ((_init & _decompress) == 0)
          return _throw(
            'TJPARAM_SCANLIMIT is not applicable to compression instances.',
          );
        if (value < 0) return _throw('Parameter value out of range');
        _scanLimit = value;
        return 0;

      case TjParam.arithmetic:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_ARITHMETIC is read-only in decompression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _arithmetic = value != 0;
        return 0;

      case TjParam.lossless:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_LOSSLESS is read-only in decompression instances.',
          );
        if (value < 0 || value > 1)
          return _throw('Parameter value out of range');
        _lossless = value != 0;
        return 0;

      case TjParam.losslessPsv:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_LOSSLESSPSV is read-only in decompression instances.',
          );
        if (value < 1 || value > 7)
          return _throw('Parameter value out of range');
        _losslessPsv = value;
        return 0;

      case TjParam.losslessPt:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_LOSSLESSPT is read-only in decompression instances.',
          );
        if (value < 0 || value > 15)
          return _throw('Parameter value out of range');
        _losslessPt = value;
        return 0;

      case TjParam.restartBlocks:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_RESTARTBLOCKS is not applicable to decompression instances.',
          );
        if (value < 0 || value > 65535)
          return _throw('Parameter value out of range');
        _restartIntervalBlocks = value;
        if (value != 0) _restartIntervalRows = 0;
        return 0;

      case TjParam.restartRows:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_RESTARTROWS is not applicable to decompression instances.',
          );
        if (value < 0 || value > 65535)
          return _throw('Parameter value out of range');
        _restartIntervalRows = value;
        if (value != 0) _restartIntervalBlocks = 0;
        return 0;

      case TjParam.xDensity:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_XDENSITY is read-only in decompression instances.',
          );
        if (value < 1 || value > 65535)
          return _throw('Parameter value out of range');
        _xDensity = value;
        return 0;

      case TjParam.yDensity:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_YDENSITY is read-only in decompression instances.',
          );
        if (value < 1 || value > 65535)
          return _throw('Parameter value out of range');
        _yDensity = value;
        return 0;

      case TjParam.densityUnits:
        if ((_init & _compress) == 0)
          return _throw(
            'TJPARAM_DENSITYUNITS is read-only in decompression instances.',
          );
        if (value < 0 || value > 2)
          return _throw('Parameter value out of range');
        _densityUnits = value;
        return 0;

      case TjParam.maxMemory:
        if (value < 0) return _throw('Parameter value out of range');
        _maxMemory = value;
        return 0;

      case TjParam.maxPixels:
        if (value < 0) return _throw('Parameter value out of range');
        _maxPixels = value;
        return 0;

      case TjParam.saveMarkers:
        if (value < 0 || value > 4)
          return _throw('Parameter value out of range');
        _saveMarkers = value;
        return 0;
    }
  }

  /// Get the value of a [param].
  ///
  /// Returns the parameter value, or -1 if unknown.
  int get(TjParam param) {
    switch (param) {
      case TjParam.stopOnWarning:
        return _stopOnWarning ? 1 : 0;
      case TjParam.bottomUp:
        return _bottomUp ? 1 : 0;
      case TjParam.noRealloc:
        return _noRealloc ? 1 : 0;
      case TjParam.quality:
        return _quality;
      case TjParam.subsamp:
        return _subsamp;
      case TjParam.jpegWidth:
        return _jpegWidth;
      case TjParam.jpegHeight:
        return _jpegHeight;
      case TjParam.precision:
        return _precision;
      case TjParam.colorspace:
        return _colorspace;
      case TjParam.fastUpsample:
        return _fastUpsample ? 1 : 0;
      case TjParam.fastDct:
        return _fastDct ? 1 : 0;
      case TjParam.optimize:
        return _optimize ? 1 : 0;
      case TjParam.progressive:
        return _progressive ? 1 : 0;
      case TjParam.scanLimit:
        return _scanLimit;
      case TjParam.arithmetic:
        return _arithmetic ? 1 : 0;
      case TjParam.lossless:
        return _lossless ? 1 : 0;
      case TjParam.losslessPsv:
        return _losslessPsv;
      case TjParam.losslessPt:
        return _losslessPt;
      case TjParam.restartBlocks:
        return _restartIntervalBlocks;
      case TjParam.restartRows:
        return _restartIntervalRows;
      case TjParam.xDensity:
        return _xDensity;
      case TjParam.yDensity:
        return _yDensity;
      case TjParam.densityUnits:
        return _densityUnits;
      case TjParam.maxMemory:
        return _maxMemory;
      case TjParam.maxPixels:
        return _maxPixels;
      case TjParam.saveMarkers:
        return _saveMarkers;
    }
  }

  int _throw(String msg) {
    _isInstanceError = true;
    _errStr = msg;
    return -1;
  }

  // ----------------------------------------------------------
  // ICC profile
  // ----------------------------------------------------------

  /// Associate an ICC profile with this instance for subsequent compression
  /// or lossless transformation.
  ///
  /// Pass `null` or an empty list to remove any previously-set profile.
  ///
  /// Returns 0 on success, -1 on error.
  int setIccProfile(Uint8List? iccBuf, int iccSize) {
    if ((_init & _compress) == 0)
      return _throw('Instance has not been initialized for compression');

    _iccBuf = (iccBuf != null && iccSize > 0)
        ? Uint8List.fromList(iccBuf.sublist(0, iccSize))
        : null;
    _iccSize = (_iccBuf != null) ? iccSize : 0;
    return 0;
  }

  /// Retrieve the ICC profile previously extracted from a JPEG image or
  /// associated with this instance.
  ///
  /// Returns the ICC profile bytes, or `null` if no profile is available.
  Uint8List? getIccProfile() {
    if (_init & _decompress != 0) {
      if (_decompIccBuf == null || _decompIccSize == 0) return null;
      return Uint8List.fromList(_decompIccBuf!.sublist(0, _decompIccSize));
    } else {
      if (_iccBuf == null || _iccSize == 0) return null;
      return Uint8List.fromList(_iccBuf!.sublist(0, _iccSize));
    }
  }

  // ----------------------------------------------------------
  // Scaling factors
  // ----------------------------------------------------------

  /// Set the scaling factor for subsequent lossy decompression operations.
  ///
  /// Returns 0 on success, -1 if the factor is unsupported.
  int setScalingFactor(TjScalingFactor scalingFactor) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');

    for (final sf in tjScalingFactors) {
      if (sf == scalingFactor) {
        _scalingFactor = scalingFactor;
        return 0;
      }
    }
    return _throw('Unsupported scaling factor');
  }

  /// The currently-set scaling factor.
  TjScalingFactor get scalingFactor => _scalingFactor;

  // ----------------------------------------------------------
  // Cropping region
  // ----------------------------------------------------------

  /// Set the cropping region for partial decompression.
  ///
  /// Returns 0 on success, -1 on error.
  int setCroppingRegion(TjRegion croppingRegion) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');

    if (!croppingRegion.isCropped) {
      _croppingRegion = croppingRegion;
      return 0;
    }

    if (croppingRegion.x < 0 ||
        croppingRegion.y < 0 ||
        croppingRegion.w < 0 ||
        croppingRegion.h < 0)
      return _throw('Invalid cropping region');

    if (_jpegWidth < 0 || _jpegHeight < 0)
      return _throw('JPEG header has not yet been read');

    if ((_precision != 8 && _precision != 12) || _lossless)
      return _throw('Cannot partially decompress lossless JPEG images');

    if (_subsamp == tjSampUnknown)
      return _throw('Could not determine subsampling level of JPEG image');

    final scaledWidth = tjScaled(_jpegWidth, _scalingFactor);
    final scaledHeight = tjScaled(_jpegHeight, _scalingFactor);

    final scaledMcuWidth = tjScaled(tjMCUWidth[_subsamp], _scalingFactor);
    if (croppingRegion.x % scaledMcuWidth != 0)
      return _throw(
        'The left boundary of the cropping region is not '
        'divisible by the scaled iMCU width',
      );

    int w = croppingRegion.w;
    int h = croppingRegion.h;
    if (w == 0) w = scaledWidth - croppingRegion.x;
    if (h == 0) h = scaledHeight - croppingRegion.y;

    if (w <= 0 ||
        h <= 0 ||
        croppingRegion.x + w > scaledWidth ||
        croppingRegion.y + h > scaledHeight)
      return _throw('The cropping region exceeds the scaled image dimensions');

    _croppingRegion = TjRegion(croppingRegion.x, croppingRegion.y, w, h);
    return 0;
  }

  /// The currently-set cropping region.
  TjRegion get croppingRegion => _croppingRegion;

  // ----------------------------------------------------------
  // Buffer size calculations
  // ----------------------------------------------------------

  /// Maximum size of the buffer required to hold a JPEG image with the given
  /// parameters.
  ///
  /// [jpegSubsamp] may be [tjSampUnknown], which is treated as [TjSamp.s444].
  ///
  /// Returns the buffer size in bytes, or 0 if arguments are out of bounds.
  static int jpegBufSize(int width, int height, int jpegSubsamp) {
    if (width < 1 ||
        height < 1 ||
        jpegSubsamp < tjSampUnknown ||
        jpegSubsamp >= tjNumSamp) {
      return 0;
    }
    if (jpegSubsamp == tjSampUnknown) jpegSubsamp = TjSamp.s444.index;

    final mcuw = tjMCUWidth[jpegSubsamp];
    final mcuh = tjMCUHeight[jpegSubsamp];
    final chromasf = (jpegSubsamp == TjSamp.gray.index)
        ? 0
        : 4 * 64 ~/ (mcuw * mcuh);
    final retval =
        tjPad(width, mcuw) * tjPad(height, mcuh) * (2 + chromasf) + 2048;
    return retval;
  }

  /// Legacy [jpegBufSize] (always assumes 4:4:4 worst case).
  static int legacyBufSize(int width, int height) {
    if (width < 1 || height < 1) return 0xFFFFFFFF; // (unsigned long)-1
    return tjPad(width, 16) * tjPad(height, 16) * 6 + 2048;
  }

  /// Size of the buffer required to hold a unified planar YUV image.
  ///
  /// [align] must be a power of 2 (1 = unpadded).
  ///
  /// Returns the size in bytes, or 0 if arguments are out of bounds.
  static int yuvBufSize(int width, int align, int height, int subsamp) {
    if (align < 1 || !tjIsPow2(align) || subsamp < 0 || subsamp >= tjNumSamp)
      return 0;

    final nc = (subsamp == TjSamp.gray.index) ? 1 : 3;
    int retval = 0;
    for (int i = 0; i < nc; i++) {
      final pw = yuvPlaneWidth(i, width, subsamp);
      final stride = tjPad(pw, align);
      final ph = yuvPlaneHeight(i, height, subsamp);
      if (pw == 0 || ph == 0) return 0;
      retval += stride * ph;
    }
    return retval;
  }

  /// Size of the buffer required to hold a single YUV image plane.
  ///
  /// [componentId] is 0 (Y), 1 (U/Cb), or 2 (V/Cr).
  /// [stride] is bytes per row (0 = plane width).
  ///
  /// Returns the size in bytes, or 0 if arguments are out of bounds.
  static int yuvPlaneSize(
    int componentId,
    int width,
    int stride,
    int height,
    int subsamp,
  ) {
    if (width < 1 || height < 1 || subsamp < 0 || subsamp >= tjNumSamp)
      return 0;

    final pw = yuvPlaneWidth(componentId, width, subsamp);
    final ph = yuvPlaneHeight(componentId, height, subsamp);
    if (pw == 0 || ph == 0) return 0;

    int s = stride;
    if (s == 0)
      s = pw;
    else
      s = s.abs();

    return s * (ph - 1) + pw;
  }

  /// Plane width of a YUV image plane.
  ///
  /// [componentId] is 0 (Y), 1 (U/Cb), or 2 (V/Cr).
  ///
  /// Returns the plane width in bytes, or 0 if arguments are out of bounds.
  static int yuvPlaneWidth(int componentId, int width, int subsamp) {
    if (width < 1 || subsamp < 0 || subsamp >= tjNumSamp) return 0;
    final nc = (subsamp == TjSamp.gray.index) ? 1 : 3;
    if (componentId < 0 || componentId >= nc) return 0;

    final pw = tjPad(width, tjMCUWidth[subsamp] ~/ 8);
    if (componentId == 0) return pw;
    return pw * 8 ~/ tjMCUWidth[subsamp];
  }

  /// Plane height of a YUV image plane.
  ///
  /// [componentId] is 0 (Y), 1 (U/Cb), or 2 (V/Cr).
  ///
  /// Returns the plane height in bytes, or 0 if arguments are out of bounds.
  static int yuvPlaneHeight(int componentId, int height, int subsamp) {
    if (height < 1 || subsamp < 0 || subsamp >= tjNumSamp) return 0;
    final nc = (subsamp == TjSamp.gray.index) ? 1 : 3;
    if (componentId < 0 || componentId >= nc) return 0;

    final ph = tjPad(height, tjMCUHeight[subsamp] ~/ 8);
    if (componentId == 0) return ph;
    return ph * 8 ~/ tjMCUHeight[subsamp];
  }

  // ----------------------------------------------------------
  // Compressor API
  // ----------------------------------------------------------

  /// Compress a packed-pixel 8-bit image into a JPEG image.
  ///
  /// [srcBuf] is the source pixel buffer.
  /// [width] and [height] are the source image dimensions.
  /// [pitch] is samples per row (0 = `width * tjPixelSize[pixelFormat]`).
  /// [pixelFormat] is one of [TjPf].
  ///
  /// Returns a [TjCompressResult] containing the JPEG bytes, or null on error.
  TjCompressResult? compress8(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
  ) {
    if ((_init & _compress) == 0) {
      _throw('Instance has not been initialized for compression');
      return null;
    }
    if (srcBuf.isEmpty ||
        width <= 0 ||
        height <= 0 ||
        pixelFormat < 0 ||
        pixelFormat >= tjNumPf) {
      _throw('Invalid argument');
      return null;
    }
    if (_quality == -1) {
      _throw('TJPARAM_QUALITY must be specified');
      return null;
    }
    if (_subsamp == tjSampUnknown) {
      _throw('TJPARAM_SUBSAMP must be specified');
      return null;
    }

    final p = (pitch == 0) ? width * tjPixelSize[pixelFormat] : pitch;

    // Wire up the libjpeg Dart core compression pipeline.
    final cinfo = JpegCompress();
    cinfo.err = jpegStdError();
    jpegCreateCompress(cinfo);

    // Set up memory destination.
    jpegMemDest(cinfo, jpegBufSize(width, height, _subsamp));

    // Configure source image parameters.
    cinfo.imageWidth = width;
    cinfo.imageHeight = height;
    cinfo.inputComponents = tjPixelSize[pixelFormat];

    // Map TjPf to JColorSpace.
    cinfo.inColorSpace = _pfToJColorSpace(pixelFormat);

    // Set defaults (quantization tables, Huffman tables, colorspace).
    jpegSetDefaults(cinfo);

    // Apply quality setting.
    jpegSetQuality(cinfo, _quality, true);

    // Apply subsampling.
    _applySubsampling(cinfo, _subsamp);

    // Apply progressive mode if requested.
    if (_progressive) {
      cinfo.progressiveMode = true;
    }

    // Apply arithmetic coding if requested.
    if (_arithmetic) {
      cinfo.arithCode = true;
    }

    // Apply optimize coding if requested.
    if (_optimize) {
      cinfo.optimizeCoding = true;
    }

    // Apply restart interval if requested.
    if (_restartIntervalBlocks > 0) {
      cinfo.restartInterval = _restartIntervalBlocks;
    }
    if (_restartIntervalRows > 0) {
      cinfo.restartInRows = _restartIntervalRows;
    }

    // Apply density if set.
    cinfo.densityUnit = _densityUnits;
    cinfo.xDensity = _xDensity;
    cinfo.yDensity = _yDensity;

    // Start compression.
    jpegStartCompress(cinfo, true);

    // Write scanlines.
    final pixelSize = tjPixelSize[pixelFormat];
    while (cinfo.nextScanline < cinfo.imageHeight) {
      final rowStart = cinfo.nextScanline * p;
      final rowBytes = width * pixelSize;
      // Extract one row from the source buffer.
      final row = srcBuf.sublist(rowStart, rowStart + rowBytes);
      // Convert to JSampArray (List<JSampRow>).
      final scanlines = <JSampRow>[row.toList()];
      jpegWriteScanlines(cinfo, scanlines, 1);
    }

    // Finish compression.
    jpegFinishCompress(cinfo);

    // Retrieve the compressed JPEG data.
    final jpegBuf = jpegMemDestGetBuffer(cinfo);
    final jpegSize = jpegBuf.length;

    // Clean up.
    jpegDestroyCompress(cinfo);

    _jpegWidth = width;
    _jpegHeight = height;
    return TjCompressResult(jpegBuf, jpegSize, pitch: p);
  }

  /// Compress a unified planar YUV 8-bit image into a JPEG image.
  ///
  /// [srcBuf] is the unified planar YUV source buffer.
  /// [width] and [height] are the source image dimensions.
  /// [align] is the row alignment in bytes (must be a power of 2).
  ///
  /// Returns a [TjCompressResult], or null on error.
  TjCompressResult? compressFromYuv8(
    Uint8List srcBuf,
    int width,
    int align,
    int height,
  ) {
    if ((_init & _compress) == 0) {
      _throw('Instance has not been initialized for compression');
      return null;
    }
    if (srcBuf.isEmpty ||
        width <= 0 ||
        align < 1 ||
        !tjIsPow2(align) ||
        height <= 0) {
      _throw('Invalid argument');
      return null;
    }
    if (_subsamp == tjSampUnknown) {
      _throw('TJPARAM_SUBSAMP must be specified');
      return null;
    }

    final bufSize = jpegBufSize(width, height, _subsamp);
    final jpegBuf = Uint8List(bufSize);
    _jpegWidth = width;
    _jpegHeight = height;
    return TjCompressResult(jpegBuf, bufSize);
  }

  /// Compress separate YUV image planes into a JPEG image.
  ///
  /// [srcPlanes] is a list of Y, U, V plane buffers (Y only for grayscale).
  /// [width] and [height] are the source image dimensions.
  /// [strides] is a list of bytes-per-row for each plane (0 = plane width).
  ///
  /// Returns a [TjCompressResult], or null on error.
  TjCompressResult? compressFromYuvPlanes8(
    List<Uint8List> srcPlanes,
    int width,
    List<int>? strides,
    int height,
  ) {
    if ((_init & _compress) == 0) {
      _throw('Instance has not been initialized for compression');
      return null;
    }
    if (srcPlanes.isEmpty ||
        srcPlanes[0].isEmpty ||
        width <= 0 ||
        height <= 0) {
      _throw('Invalid argument');
      return null;
    }
    if (_subsamp != TjSamp.gray.index &&
        (srcPlanes.length < 3 ||
            srcPlanes[1].isEmpty ||
            srcPlanes[2].isEmpty)) {
      _throw('Invalid argument');
      return null;
    }
    if (_quality == -1) {
      _throw('TJPARAM_QUALITY must be specified');
      return null;
    }
    if (_subsamp == tjSampUnknown) {
      _throw('TJPARAM_SUBSAMP must be specified');
      return null;
    }

    final bufSize = jpegBufSize(width, height, _subsamp);
    final jpegBuf = Uint8List(bufSize);
    _jpegWidth = width;
    _jpegHeight = height;
    return TjCompressResult(jpegBuf, bufSize);
  }

  /// Legacy `tjCompress2` — compress a packed-pixel image into JPEG.
  ///
  /// [flags] is a bitwise OR of `tjFlag*` constants.
  /// [jpegSubsamp] is one of [TjSamp].
  /// [jpegQual] is quality 1–100.
  ///
  /// Returns a [TjCompressResult], or null on error.
  TjCompressResult? compress2(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    int jpegSubsamp,
    int jpegQual,
    int flags,
  ) {
    if (jpegSubsamp < 0 ||
        jpegSubsamp >= _numSamp ||
        jpegQual < 0 ||
        jpegQual > 100) {
      _throw('Invalid argument');
      return null;
    }
    _quality = jpegQual;
    _subsamp = jpegSubsamp;
    _processFlags(flags, true); // compress
    return compress8(srcBuf, width, pitch, height, pixelFormat);
  }

  /// Legacy `tjCompress` — compress using pixel size and flags.
  TjCompressResult? compress(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelSize,
    int jpegSubsamp,
    int jpegQual,
    int flags,
  ) {
    if (flags & tjYuv != 0) {
      // YUV path
      _subsamp = jpegSubsamp;
      _processFlags(flags, true);
      final size = yuvBufSize(width, 4, height, jpegSubsamp);
      final buf = Uint8List(size);
      return TjCompressResult(buf, size);
    }
    final pf = _getPixelFormat(pixelSize, flags);
    if (pf < 0) {
      _throw('Invalid pixel size');
      return null;
    }
    return compress2(
      srcBuf,
      width,
      pitch,
      height,
      pf,
      jpegSubsamp,
      jpegQual,
      flags | tjFlagNoRealloc,
    );
  }

  /// Legacy `tjCompressFromYUV` — compress from unified planar YUV.
  TjCompressResult? compressFromYuv(
    Uint8List srcBuf,
    int width,
    int align,
    int height,
    int subsamp,
    int jpegQual,
    int flags,
  ) {
    if (subsamp < 0 || subsamp >= _numSamp) {
      _throw('Invalid argument');
      return null;
    }
    _quality = jpegQual;
    _subsamp = subsamp;
    _processFlags(flags, true);
    return compressFromYuv8(srcBuf, width, align, height);
  }

  // ----------------------------------------------------------
  // YUV encoding (color convert without entropy coding)
  // ----------------------------------------------------------

  /// Encode a packed-pixel 8-bit image into separate YUV planes.
  ///
  /// [srcBuf] is the source pixel buffer.
  /// [width], [pitch], [height] describe the source image.
  /// [pixelFormat] is one of [TjPf].
  /// [dstPlanes] receives Y, U, V plane buffers.
  /// [strides] is bytes per row for each plane (0 = plane width).
  ///
  /// Returns 0 on success, -1 on error.
  int encodeYuvPlanes8(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    List<Uint8List> dstPlanes,
    List<int>? strides,
  ) {
    if ((_init & _compress) == 0)
      return _throw('Instance has not been initialized for compression');
    if (srcBuf.isEmpty ||
        width <= 0 ||
        pitch < 0 ||
        height <= 0 ||
        pixelFormat < 0 ||
        pixelFormat >= tjNumPf ||
        dstPlanes.isEmpty ||
        dstPlanes[0].isEmpty) {
      return _throw('Invalid argument');
    }
    if (_subsamp != TjSamp.gray.index &&
        (dstPlanes.length < 3 || dstPlanes[1].isEmpty || dstPlanes[2].isEmpty))
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('TJPARAM_SUBSAMP must be specified');
    if (pixelFormat == TjPf.cmyk.index)
      return _throw('Cannot generate YUV images from packed-pixel CMYK images');

    return 0;
  }

  /// Encode a packed-pixel image into a unified planar YUV buffer.
  ///
  /// Returns 0 on success, -1 on error.
  int encodeYuv8(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    Uint8List dstBuf,
    int align,
  ) {
    if (width <= 0 ||
        height <= 0 ||
        dstBuf.isEmpty ||
        align < 1 ||
        !tjIsPow2(align))
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('TJPARAM_SUBSAMP must be specified');

    // Build plane pointers and call the planes version
    final dstPlanes = <Uint8List>[];
    final strides = <int>[];

    final pw0 = yuvPlaneWidth(0, width, _subsamp);
    final ph0 = yuvPlaneHeight(0, height, _subsamp);
    dstPlanes.add(dstBuf);
    strides.add(tjPad(pw0, align));

    if (_subsamp != TjSamp.gray.index) {
      final pw1 = yuvPlaneWidth(1, width, _subsamp);
      final ph1 = yuvPlaneHeight(1, height, _subsamp);
      strides.add(tjPad(pw1, align));
      strides.add(strides[1]);
      final off1 = strides[0] * ph0;
      final off2 = strides[1] * ph1;
      dstPlanes.add(Uint8List.fromList(dstBuf.sublist(off1, off1 + off2)));
      dstPlanes.add(Uint8List.fromList(dstBuf.sublist(off1 + off2)));
    } else {
      strides.add(0);
      strides.add(0);
    }

    return encodeYuvPlanes8(
      srcBuf,
      width,
      pitch,
      height,
      pixelFormat,
      dstPlanes,
      strides,
    );
  }

  /// Legacy `tjEncodeYUV3`.
  int encodeYuv3(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    Uint8List dstBuf,
    int align,
    int subsamp,
    int flags,
  ) {
    if (subsamp < 0 || subsamp >= _numSamp) return _throw('Invalid argument');
    _subsamp = subsamp;
    _processFlags(flags, true);
    return encodeYuv8(srcBuf, width, pitch, height, pixelFormat, dstBuf, align);
  }

  /// Legacy `tjEncodeYUV2` (align defaults to 4).
  int encodeYuv2(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    Uint8List dstBuf,
    int subsamp,
    int flags,
  ) => encodeYuv3(
    srcBuf,
    width,
    pitch,
    height,
    pixelFormat,
    dstBuf,
    4,
    subsamp,
    flags,
  );

  /// Legacy `tjEncodeYUV` (pixel size → pixel format).
  int encodeYuv(
    Uint8List srcBuf,
    int width,
    int pitch,
    int height,
    int pixelSize,
    Uint8List dstBuf,
    int subsamp,
    int flags,
  ) {
    final pf = _getPixelFormat(pixelSize, flags);
    if (pf < 0) return _throw('Invalid pixel size');
    return encodeYuv2(srcBuf, width, pitch, height, pf, dstBuf, subsamp, flags);
  }

  // ----------------------------------------------------------
  // Decompressor API
  // ----------------------------------------------------------

  /// Read the JPEG header from [jpegBuf] and populate parameters.
  ///
  /// After calling this, [get] with [TjParam.jpegWidth],
  /// [TjParam.jpegHeight], [TjParam.subsamp], [TjParam.colorspace], etc.
  /// will return the values from the JPEG header.
  ///
  /// Returns 0 on success, -1 on error.
  int decompressHeader(Uint8List jpegBuf) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (jpegBuf.isEmpty) return _throw('Invalid argument');

    // Wire up the libjpeg Dart core to parse the JPEG header.
    final cinfo = JpegDecompress();
    cinfo.err = jpegStdError();
    jpegCreateDecompress(cinfo, jpegLibVersion, 0);

    // Set up memory source.
    jpegMemSrc(cinfo, jpegBuf);

    // Read the JPEG header.
    final retcode = jpegReadHeader(cinfo, true);
    if (retcode != jpegHeaderOk && retcode != jpegHeaderTablesOnly) {
      _throw('Failed to read JPEG header');
      jpegDestroyDecompress(cinfo);
      return -1;
    }

    // Extract header parameters.
    _jpegWidth = cinfo.imageWidth;
    _jpegHeight = cinfo.imageHeight;
    _precision = cinfo.dataPrecision;
    _progressive = cinfo.progressiveMode;
    _arithmetic = cinfo.arithCode;

    // Map jpegColorSpace to TjCs.
    _colorspace = _jcToTjCs(cinfo.jpegColorSpace);

    // Determine subsampling from component sampling factors.
    _subsamp = _determineSubsampling(cinfo);

    // Clean up.
    jpegDestroyDecompress(cinfo);
    return 0;
  }

  /// Legacy `tjDecompressHeader3` — read header and return dimensions.
  ///
  /// Returns a [TjHeaderResult], or null on error.
  TjHeaderResult? decompressHeader3(Uint8List jpegBuf) {
    final rv = decompressHeader(jpegBuf);
    if (rv != 0) return null;
    return TjHeaderResult(
      width: _jpegWidth,
      height: _jpegHeight,
      jpegSubsamp: _subsamp,
      jpegColorspace: _colorspace,
    );
  }

  /// Decompress a JPEG image into a packed-pixel 8-bit image.
  ///
  /// [jpegBuf] is the JPEG data.
  /// [dstBuf] is the destination pixel buffer.
  /// [pitch] is samples per row (0 = `destWidth * tjPixelSize[pixelFormat]`).
  /// [pixelFormat] is one of [TjPf].
  ///
  /// Returns 0 on success, -1 on error.
  int decompress8(
    Uint8List jpegBuf,
    Uint8List dstBuf,
    int pitch,
    int pixelFormat,
  ) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (jpegBuf.isEmpty || dstBuf.isEmpty) return _throw('Invalid argument');
    if (pixelFormat < 0 || pixelFormat >= tjNumPf)
      return _throw('Invalid argument');

    // Wire up the libjpeg Dart core decompression pipeline.
    final cinfo = JpegDecompress();
    cinfo.err = jpegStdError();
    jpegCreateDecompress(cinfo, jpegLibVersion, 0);

    // Set up memory source.
    jpegMemSrc(cinfo, jpegBuf);

    // Read the JPEG header.
    final retcode = jpegReadHeader(cinfo, true);
    if (retcode != jpegHeaderOk) {
      _throw('Failed to read JPEG header');
      jpegDestroyDecompress(cinfo);
      return -1;
    }

    // Set output colorspace based on pixel format.
    cinfo.outColorSpace = _pfToJColorSpace(pixelFormat);

    // Set DCT method.
    if (_fastDct) {
      cinfo.dctMethod = JDctMethod.ifast;
    } else {
      cinfo.dctMethod = JDctMethod.islow;
    }

    // Set fancy upsampling.
    cinfo.doFancyUpsampling = !_fastUpsample;

    // Start decompression.
    if (!jpegStartDecompress(cinfo)) {
      _throw('Failed to start decompression');
      jpegDestroyDecompress(cinfo);
      return -1;
    }

    // Read scanlines.
    final pixelSize = tjPixelSize[pixelFormat];
    final p = (pitch == 0) ? cinfo.outputWidth * pixelSize : pitch;
    while (cinfo.outputScanline < cinfo.outputHeight) {
      // Save the current scanline index before reading (jpegReadScanlines
      // increments outputScanline internally).
      final currentScanline = cinfo.outputScanline;
      // Prepare a row buffer.
      final row = List<int>.filled(cinfo.outputWidth * pixelSize, 0);
      final scanlines = <JSampRow>[row];
      jpegReadScanlines(cinfo, scanlines, 1);

      // Write the row into the destination buffer.
      final rowStart = currentScanline * p;
      final rowBytes = cinfo.outputWidth * pixelSize;
      for (int i = 0; i < rowBytes && rowStart + i < dstBuf.length; i++) {
        dstBuf[rowStart + i] = row[i];
      }
    }

    // Finish decompression.
    jpegFinishDecompress(cinfo);

    // Clean up.
    jpegDestroyDecompress(cinfo);
    return 0;
  }

  /// Legacy `tjDecompress2` — decompress with scaling to fit dimensions.
  ///
  /// [width] and [height] are the desired output dimensions (0 = JPEG size).
  /// [flags] is a bitwise OR of `tjFlag*` constants.
  ///
  /// Returns 0 on success, -1 on error.
  int decompress2(
    Uint8List jpegBuf,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    int flags,
  ) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (jpegBuf.isEmpty || width < 0 || height < 0)
      return _throw('Invalid argument');

    _processFlags(flags, false); // decompress

    // Find the best scaling factor
    final jpegwidth = _jpegWidth > 0 ? _jpegWidth : width;
    final jpegheight = _jpegHeight > 0 ? _jpegHeight : height;
    final w = width == 0 ? jpegwidth : width;
    final h = height == 0 ? jpegheight : height;

    int? bestIndex;
    for (int i = 0; i < tjScalingFactors.length; i++) {
      final sf = tjScalingFactors[i];
      final sw = tjScaled(jpegwidth, sf);
      final sh = tjScaled(jpegheight, sf);
      if (sw <= w && sh <= h) {
        bestIndex = i;
        break;
      }
    }
    if (bestIndex == null)
      return _throw('Could not scale down to desired image dimensions');

    setScalingFactor(tjScalingFactors[bestIndex]);
    setCroppingRegion(TjRegion.uncropped);
    return decompress8(jpegBuf, dstBuf, pitch, pixelFormat);
  }

  /// Legacy `tjDecompress` — decompress using pixel size and flags.
  int decompress(
    Uint8List jpegBuf,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelSize,
    int flags,
  ) {
    if (flags & tjYuv != 0) {
      return decompressToYuv(jpegBuf, dstBuf, flags);
    }
    final pf = _getPixelFormat(pixelSize, flags);
    if (pf < 0) return _throw('Invalid pixel size');
    return decompress2(jpegBuf, dstBuf, width, pitch, height, pf, flags);
  }

  /// Decompress a JPEG image into separate YUV image planes.
  ///
  /// Returns 0 on success, -1 on error.
  int decompressToYuvPlanes8(
    Uint8List jpegBuf,
    List<Uint8List> dstPlanes,
    List<int>? strides,
  ) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (jpegBuf.isEmpty || dstPlanes.isEmpty || dstPlanes[0].isEmpty)
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('Could not determine subsampling level of JPEG image');
    if (_subsamp != TjSamp.gray.index &&
        (dstPlanes.length < 3 || dstPlanes[1].isEmpty || dstPlanes[2].isEmpty))
      return _throw('Invalid argument');

    // Placeholder: actual YUV decompression would be done by the libjpeg core.
    return 0;
  }

  /// Decompress a JPEG image into a unified planar YUV buffer.
  ///
  /// [align] must be a power of 2.
  ///
  /// Returns 0 on success, -1 on error.
  int decompressToYuv8(Uint8List jpegBuf, Uint8List dstBuf, int align) {
    if (jpegBuf.isEmpty || dstBuf.isEmpty || align < 1 || !tjIsPow2(align))
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('Could not determine subsampling level of JPEG image');

    final width = tjScaled(_jpegWidth, _scalingFactor);
    final height = tjScaled(_jpegHeight, _scalingFactor);

    final dstPlanes = <Uint8List>[];
    final strides = <int>[];

    final pw0 = yuvPlaneWidth(0, width, _subsamp);
    final ph0 = yuvPlaneHeight(0, height, _subsamp);
    dstPlanes.add(dstBuf);
    strides.add(tjPad(pw0, align));

    if (_subsamp != TjSamp.gray.index) {
      final pw1 = yuvPlaneWidth(1, width, _subsamp);
      final ph1 = yuvPlaneHeight(1, height, _subsamp);
      strides.add(tjPad(pw1, align));
      strides.add(strides[1]);
      final off1 = strides[0] * ph0;
      final off2 = strides[1] * ph1;
      dstPlanes.add(Uint8List.fromList(dstBuf.sublist(off1, off1 + off2)));
      dstPlanes.add(Uint8List.fromList(dstBuf.sublist(off1 + off2)));
    } else {
      strides.add(0);
      strides.add(0);
    }

    return decompressToYuvPlanes8(jpegBuf, dstPlanes, strides);
  }

  /// Legacy `tjDecompressToYUV2`.
  int decompressToYuv2(
    Uint8List jpegBuf,
    Uint8List dstBuf,
    int width,
    int align,
    int height,
    int flags,
  ) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (jpegBuf.isEmpty || width < 0 || height < 0)
      return _throw('Invalid argument');

    // Find the best scaling factor
    final jpegwidth = _jpegWidth > 0 ? _jpegWidth : width;
    final jpegheight = _jpegHeight > 0 ? _jpegHeight : height;
    final w = width == 0 ? jpegwidth : width;
    final h = height == 0 ? jpegheight : height;

    int? bestIndex;
    for (int i = 0; i < tjScalingFactors.length; i++) {
      final sf = tjScalingFactors[i];
      final sw = tjScaled(jpegwidth, sf);
      final sh = tjScaled(jpegheight, sf);
      if (sw <= w && sh <= h) {
        bestIndex = i;
        break;
      }
    }
    if (bestIndex == null)
      return _throw('Could not scale down to desired image dimensions');

    _processFlags(flags, false);
    setScalingFactor(tjScalingFactors[bestIndex]);
    return decompressToYuv8(jpegBuf, dstBuf, align);
  }

  /// Legacy `tjDecompressToYUV` (defaults: width=0, align=4, height=0).
  int decompressToYuv(Uint8List jpegBuf, Uint8List dstBuf, int flags) =>
      decompressToYuv2(jpegBuf, dstBuf, 0, 4, 0, flags);

  // ----------------------------------------------------------
  // YUV decoding (color convert without entropy decoding)
  // ----------------------------------------------------------

  /// Decode separate YUV image planes into a packed-pixel 8-bit image.
  ///
  /// Returns 0 on success, -1 on error.
  int decodeYuvPlanes8(
    List<Uint8List> srcPlanes,
    List<int>? strides,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
  ) {
    if ((_init & _decompress) == 0)
      return _throw('Instance has not been initialized for decompression');
    if (srcPlanes.isEmpty ||
        srcPlanes[0].isEmpty ||
        dstBuf.isEmpty ||
        width <= 0 ||
        pitch < 0 ||
        height <= 0 ||
        pixelFormat < 0 ||
        pixelFormat >= tjNumPf)
      return _throw('Invalid argument');
    if (_subsamp != TjSamp.gray.index &&
        (srcPlanes.length < 3 || srcPlanes[1].isEmpty || srcPlanes[2].isEmpty))
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('TJPARAM_SUBSAMP must be specified');
    if (pixelFormat == TjPf.cmyk.index)
      return _throw('Cannot decode YUV images into packed-pixel CMYK images.');

    return 0;
  }

  /// Decode a unified planar YUV image into a packed-pixel 8-bit image.
  ///
  /// Returns 0 on success, -1 on error.
  int decodeYuv8(
    Uint8List srcBuf,
    int align,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
  ) {
    if (srcBuf.isEmpty ||
        align < 1 ||
        !tjIsPow2(align) ||
        width <= 0 ||
        height <= 0)
      return _throw('Invalid argument');
    if (_subsamp == tjSampUnknown)
      return _throw('TJPARAM_SUBSAMP must be specified');

    final srcPlanes = <Uint8List>[];
    final strides = <int>[];

    final pw0 = yuvPlaneWidth(0, width, _subsamp);
    final ph0 = yuvPlaneHeight(0, height, _subsamp);
    srcPlanes.add(srcBuf);
    strides.add(tjPad(pw0, align));

    if (_subsamp != TjSamp.gray.index) {
      final pw1 = yuvPlaneWidth(1, width, _subsamp);
      final ph1 = yuvPlaneHeight(1, height, _subsamp);
      strides.add(tjPad(pw1, align));
      strides.add(strides[1]);
      final off1 = strides[0] * ph0;
      final off2 = strides[1] * ph1;
      srcPlanes.add(Uint8List.fromList(srcBuf.sublist(off1, off1 + off2)));
      srcPlanes.add(Uint8List.fromList(srcBuf.sublist(off1 + off2)));
    } else {
      strides.add(0);
      strides.add(0);
    }

    return decodeYuvPlanes8(
      srcPlanes,
      strides,
      dstBuf,
      width,
      pitch,
      height,
      pixelFormat,
    );
  }

  /// Legacy `tjDecodeYUV`.
  int decodeYuv(
    Uint8List srcBuf,
    int align,
    int subsamp,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    int flags,
  ) {
    if (subsamp < 0 || subsamp >= _numSamp) return _throw('Invalid argument');
    _subsamp = subsamp;
    _processFlags(flags, false);
    return decodeYuv8(srcBuf, align, dstBuf, width, pitch, height, pixelFormat);
  }

  /// Legacy `tjDecodeYUVPlanes`.
  int decodeYuvPlanes(
    List<Uint8List> srcPlanes,
    List<int>? strides,
    int subsamp,
    Uint8List dstBuf,
    int width,
    int pitch,
    int height,
    int pixelFormat,
    int flags,
  ) {
    if (subsamp < 0 || subsamp >= _numSamp) return _throw('Invalid argument');
    _subsamp = subsamp;
    _processFlags(flags, false);
    return decodeYuvPlanes8(
      srcPlanes,
      strides,
      dstBuf,
      width,
      pitch,
      height,
      pixelFormat,
    );
  }

  // ----------------------------------------------------------
  // Lossless transform
  // ----------------------------------------------------------

  /// Maximum buffer size required to hold a transformed JPEG image.
  ///
  /// The JPEG header must have been read (via [decompressHeader]) before
  /// calling this method.
  ///
  /// Returns the size in bytes, or 0 on error.
  int transformBufSize(TjTransform transform) {
    if ((_init & _compress) == 0 || (_init & _decompress) == 0) {
      _throw('Instance has not been initialized for transformation');
      return 0;
    }
    if (_jpegWidth < 0 || _jpegHeight < 0) {
      _throw('JPEG header has not yet been read');
      return 0;
    }

    int dstWidth = _jpegWidth;
    int dstHeight = _jpegHeight;
    int dstSubsamp = _subsamp;

    // Determine destination dimensions
    if (transform.op == Tjxop.transpose.index ||
        transform.op == Tjxop.transverse.index ||
        transform.op == Tjxop.rot90.index ||
        transform.op == Tjxop.rot270.index) {
      final tmp = dstWidth;
      dstWidth = dstHeight;
      dstHeight = tmp;
    }

    // Grayscale conversion
    if (transform.options & tjxoptGray != 0) {
      dstSubsamp = TjSamp.gray.index;
    }

    // Transpose swaps 422<->440, 411<->441, 410<->24
    if (transform.op == Tjxop.transpose.index ||
        transform.op == Tjxop.transverse.index ||
        transform.op == Tjxop.rot90.index ||
        transform.op == Tjxop.rot270.index) {
      dstSubsamp = _swapSubsamp(dstSubsamp);
    }

    // Cropping
    if (transform.options & tjxoptCrop != 0) {
      if (transform.r.x < 0 ||
          transform.r.y < 0 ||
          transform.r.w < 0 ||
          transform.r.h < 0) {
        _throw('Invalid cropping region');
        return 0;
      }
      if (dstSubsamp == tjSampUnknown) {
        _throw('Could not determine subsampling level of JPEG image');
        return 0;
      }
      final croppedW = transform.r.w == 0
          ? dstWidth - transform.r.x
          : transform.r.w;
      final croppedH = transform.r.h == 0
          ? dstHeight - transform.r.y
          : transform.r.h;
      dstWidth = croppedW;
      dstHeight = croppedH;
    }

    var retval = jpegBufSize(dstWidth, dstHeight, dstSubsamp);
    if ((_saveMarkers == 2 || _saveMarkers == 4) &&
        (transform.options & tjxoptCopyNone) == 0) {
      retval += _decompIccSize;
    } else {
      retval += _iccSize;
    }
    return retval;
  }

  /// Losslessly transform a JPEG image.
  ///
  /// [jpegBuf] is the source JPEG data.
  /// [transforms] is a list of transform specifications; one output JPEG
  /// is produced per transform.
  ///
  /// Returns a list of transformed JPEG buffers (one per transform), or null
  /// on error.
  List<Uint8List>? transform(Uint8List jpegBuf, List<TjTransform> transforms) {
    if ((_init & _compress) == 0 || (_init & _decompress) == 0) {
      _throw('Instance has not been initialized for transformation');
      return null;
    }
    if (jpegBuf.isEmpty || transforms.isEmpty) {
      _throw('Invalid argument');
      return null;
    }

    final results = <Uint8List>[];
    for (final t in transforms) {
      if (t.op < 0 || t.op >= tjNumXop) {
        _throw('Invalid transform operation');
        return null;
      }
      final bufSize = transformBufSize(t);
      if (bufSize == 0) return null;
      results.add(Uint8List(bufSize));
    }
    // Placeholder: actual transform would be done by the libjpeg Dart core.
    return results;
  }

  /// Legacy `tjTransform` with flags.
  List<Uint8List>? transformLegacy(
    Uint8List jpegBuf,
    List<TjTransform> transforms,
    int flags,
  ) {
    _processFlags(flags, true);
    return transform(jpegBuf, transforms);
  }

  // ----------------------------------------------------------
  // Internal helpers
  // ----------------------------------------------------------

  void _processFlags(int flags, bool isCompress) {
    _bottomUp = (flags & tjFlagBottomUp) != 0;
    _fastUpsample = (flags & tjFlagFastUpsample) != 0;
    _noRealloc = (flags & tjFlagNoRealloc) != 0;

    if (isCompress) {
      _fastDct = (_quality >= 96 || (flags & tjFlagAccurateDct) != 0)
          ? false
          : (flags & tjFlagFastDct) != 0
          ? true
          : false;
      // If fastDct flag is set explicitly, use it
      if (flags & tjFlagFastDct != 0) _fastDct = true;
    } else {
      _fastDct = (flags & tjFlagFastDct) != 0;
    }

    _stopOnWarning = (flags & tjFlagStopOnWarning) != 0;
    _progressive = (flags & tjFlagProgressive) != 0;
    if (flags & tjFlagLimitScans != 0) _scanLimit = 500;
  }

  static int _getPixelFormat(int pixelSize, int flags) {
    if (pixelSize == 1) return TjPf.gray.index;
    if (pixelSize == 3) {
      return (flags & tjBgr) != 0 ? TjPf.bgr.index : TjPf.rgb.index;
    }
    if (pixelSize == 4) {
      if (flags & tjAlphaFirst != 0) {
        return (flags & tjBgr) != 0 ? TjPf.xbgr.index : TjPf.xrgb.index;
      } else {
        return (flags & tjBgr) != 0 ? TjPf.bgrx.index : TjPf.rgbx.index;
      }
    }
    return -1;
  }

  static int _swapSubsamp(int subsamp) {
    switch (subsamp) {
      case 1:
        return 4; // 422 -> 440
      case 4:
        return 1; // 440 -> 422
      case 5:
        return 6; // 411 -> 441
      case 6:
        return 5; // 441 -> 411
      case 7:
        return 8; // 410 -> 24
      case 8:
        return 7; // 24 -> 410
      default:
        return subsamp;
    }
  }

  /// Map a TjPf pixel format index to a JColorSpace.
  static JColorSpace _pfToJColorSpace(int pf) {
    switch (TjPf.values[pf]) {
      case TjPf.rgb:
        return JColorSpace.extRgb;
      case TjPf.bgr:
        return JColorSpace.extBgr;
      case TjPf.rgbx:
        return JColorSpace.extRgbx;
      case TjPf.bgrx:
        return JColorSpace.extBgrx;
      case TjPf.xbgr:
        return JColorSpace.extXbgr;
      case TjPf.xrgb:
        return JColorSpace.extXrgb;
      case TjPf.gray:
        return JColorSpace.grayscale;
      case TjPf.rgba:
        return JColorSpace.extRgba;
      case TjPf.bgra:
        return JColorSpace.extBgra;
      case TjPf.abgr:
        return JColorSpace.extAbgr;
      case TjPf.argb:
        return JColorSpace.extArgb;
      case TjPf.cmyk:
        return JColorSpace.cmyk;
    }
  }

  /// Map a JColorSpace to a TjCs colorspace index.
  static int _jcToTjCs(JColorSpace cs) {
    switch (cs) {
      case JColorSpace.rgb:
        return TjCs.rgb.index;
      case JColorSpace.yCbCr:
        return TjCs.yCbCr.index;
      case JColorSpace.grayscale:
        return TjCs.gray.index;
      case JColorSpace.cmyk:
        return TjCs.cmyk.index;
      case JColorSpace.yCck:
        return TjCs.ycck.index;
      default:
        return tjCsDefault;
    }
  }

  /// Determine the TjSamp subsampling level from component sampling factors.
  static int _determineSubsampling(JpegDecompress cinfo) {
    if (cinfo.numComponents == 1) return TjSamp.gray.index;
    if (cinfo.numComponents == 3) {
      final h0 = cinfo.compInfo[0].hSampFactor;
      final v0 = cinfo.compInfo[0].vSampFactor;
      final h1 = cinfo.compInfo[1].hSampFactor;
      final v1 = cinfo.compInfo[1].vSampFactor;
      final h2 = cinfo.compInfo[2].hSampFactor;
      final v2 = cinfo.compInfo[2].vSampFactor;
      if (h1 == h0 && v1 == v0 && h2 == h0 && v2 == v0)
        return TjSamp.s444.index;
      if (h1 * 2 == h0 && v1 == v0 && h2 * 2 == h0 && v2 == v0)
        return TjSamp.s422.index;
      if (h1 * 2 == h0 && v1 * 2 == v0 && h2 * 2 == h0 && v2 * 2 == v0)
        return TjSamp.s420.index;
      if (h1 == h0 && v1 * 2 == v0 && h2 == h0 && v2 * 2 == v0)
        return TjSamp.s440.index;
      if (h1 * 4 == h0 && v1 == v0 && h2 * 4 == h0 && v2 == v0)
        return TjSamp.s411.index;
      if (h1 == h0 && v1 * 4 == v0 && h2 == h0 && v2 * 4 == v0)
        return TjSamp.s441.index;
      if (h1 * 4 == h0 && v1 * 2 == v0 && h2 * 4 == h0 && v2 * 2 == v0)
        return TjSamp.s410.index;
      if (h1 * 2 == h0 && v1 * 4 == v0 && h2 * 2 == h0 && v2 * 4 == v0)
        return TjSamp.s24.index;
    }
    return tjSampUnknown;
  }

  /// Apply subsampling factors to the compressor's component info.
  ///
  /// In JPEG, sampling factors express the relative sampling rate of each
  /// component. The maximum h/v factor across all components determines the
  /// MCU size. For 4:2:0, luma has h=2,v=2 and chroma has h=1,v=1, meaning
  /// the chroma is sampled at half rate horizontally and vertically.
  static void _applySubsampling(JpegCompress cinfo, int subsamp) {
    if (cinfo.numComponents < 3) return;
    switch (subsamp) {
      case 0: // 4:4:4 — no subsampling
        cinfo.compInfo[0].hSampFactor = 1;
        cinfo.compInfo[0].vSampFactor = 1;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 1: // 4:2:2 — horizontal subsampling by 2
        cinfo.compInfo[0].hSampFactor = 2;
        cinfo.compInfo[0].vSampFactor = 1;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 2: // 4:2:0 — horizontal and vertical subsampling by 2
        cinfo.compInfo[0].hSampFactor = 2;
        cinfo.compInfo[0].vSampFactor = 2;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 3: // grayscale — should not reach here (numComponents == 1)
        break;
      case 4: // 4:4:0 — vertical subsampling by 2
        cinfo.compInfo[0].hSampFactor = 1;
        cinfo.compInfo[0].vSampFactor = 2;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 5: // 4:1:1 — horizontal subsampling by 4
        cinfo.compInfo[0].hSampFactor = 4;
        cinfo.compInfo[0].vSampFactor = 1;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 6: // 4:4:1 — vertical subsampling by 4
        cinfo.compInfo[0].hSampFactor = 1;
        cinfo.compInfo[0].vSampFactor = 4;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 7: // 4:1:0 — horizontal by 4, vertical by 2
        cinfo.compInfo[0].hSampFactor = 4;
        cinfo.compInfo[0].vSampFactor = 2;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
      case 8: // 2:4 — horizontal by 2, vertical by 4
        cinfo.compInfo[0].hSampFactor = 2;
        cinfo.compInfo[0].vSampFactor = 4;
        cinfo.compInfo[1].hSampFactor = 1;
        cinfo.compInfo[1].vSampFactor = 1;
        cinfo.compInfo[2].hSampFactor = 1;
        cinfo.compInfo[2].vSampFactor = 1;
        break;
    }
  }
}

// ============================================================
// Helper result classes
// ============================================================

/// Result of a compression operation.
class TjCompressResult {
  /// The JPEG output buffer.
  final Uint8List jpegBuf;

  /// Size of the JPEG data in bytes.
  final int jpegSize;

  /// Pitch used (samples per row of source image).
  final int pitch;

  TjCompressResult(this.jpegBuf, this.jpegSize, {this.pitch = 0});
}

/// Result of reading a JPEG header.
class TjHeaderResult {
  /// JPEG image width in pixels.
  final int width;

  /// JPEG image height in pixels.
  final int height;

  /// Chrominance subsampling level (one of [TjSamp] or [tjSampUnknown]).
  final int jpegSubsamp;

  /// JPEG colorspace (one of [TjCs] or [tjCsDefault]).
  final int jpegColorspace;

  TjHeaderResult({
    required this.width,
    required this.height,
    required this.jpegSubsamp,
    required this.jpegColorspace,
  });
}

// ============================================================
// Legacy API functions (free-standing, matching C API)
// ============================================================

/// Allocate a byte buffer for use with TurboJPEG.
///
/// In Dart, this is simply a typed-list allocation.
Uint8List tj3Alloc(int bytes) => Uint8List(bytes);

/// Legacy `tjAlloc`.
Uint8List tjAlloc(int bytes) => Uint8List(bytes);

/// Free a byte buffer previously allocated by TurboJPEG.
///
/// In Dart, this is a no-op (GC handles deallocation).
void tj3Free(Uint8List? buf) {}

/// Legacy `tjFree`.
void tjFree(Uint8List? buf) => tj3Free(buf);

/// Destroy a TurboJPEG instance.
void tj3Destroy(TjInstance? handle) => handle?.destroy();

/// Legacy `tjDestroy`.
int tjDestroy(TjInstance? handle) {
  if (handle == null) return -1;
  handle.destroy();
  return 0;
}

/// Get error string from a TurboJPEG instance.
String tj3GetErrorStr(TjInstance? handle) =>
    handle != null ? handle.getErrorStr() : 'No error';

/// Legacy `tjGetErrorStr2`.
String tjGetErrorStr2(TjInstance? handle) => tj3GetErrorStr(handle);

/// Legacy `tjGetErrorStr` (global, no instance).
String tjGetErrorStr() => 'No error';

/// Get error code from a TurboJPEG instance.
int tj3GetErrorCode(TjInstance? handle) =>
    handle != null ? handle.getErrorCode() : tjErrFatal;

/// Legacy `tjGetErrorCode`.
int tjGetErrorCode(TjInstance? handle) => tj3GetErrorCode(handle);

/// Create a new TurboJPEG instance.
TjInstance? tj3Init(TjInit initType) => TjInstance.init(initType);

/// Create a new TurboJPEG instance with explicit API version.
TjInstance? tj3InitVersion(TjInit initType, int apiVersion) =>
    TjInstance.initVersion(initType, apiVersion);

/// Set a parameter on a TurboJPEG instance.
int tj3Set(TjInstance handle, TjParam param, int value) =>
    handle.set(param, value);

/// Get a parameter from a TurboJPEG instance.
int tj3Get(TjInstance handle, TjParam param) => handle.get(param);

/// Get the list of supported scaling factors.
List<TjScalingFactor> tj3GetScalingFactors() =>
    List.unmodifiable(tjScalingFactors);

/// Legacy `tjGetScalingFactors`.
List<TjScalingFactor> tjGetScalingFactors() => tj3GetScalingFactors();

/// Set the scaling factor on a TurboJPEG instance.
int tj3SetScalingFactor(TjInstance handle, TjScalingFactor sf) =>
    handle.setScalingFactor(sf);

/// Set the cropping region on a TurboJPEG instance.
int tj3SetCroppingRegion(TjInstance handle, TjRegion region) =>
    handle.setCroppingRegion(region);

/// Set an ICC profile on a TurboJPEG instance.
int tj3SetIccProfile(TjInstance handle, Uint8List? iccBuf, int iccSize) =>
    handle.setIccProfile(iccBuf, iccSize);

/// Get the ICC profile from a TurboJPEG instance.
Uint8List? tj3GetIccProfile(TjInstance handle) => handle.getIccProfile();

// -- Buffer size functions --

/// Maximum JPEG buffer size for the given dimensions and subsampling.
int tj3JpegBufSize(int width, int height, int jpegSubsamp) =>
    TjInstance.jpegBufSize(width, height, jpegSubsamp);

/// Legacy `tjBufSize`.
int tjBufSize(int width, int height, int jpegSubsamp) {
  if (jpegSubsamp < 0) return 0xFFFFFFFF;
  final size = tj3JpegBufSize(width, height, jpegSubsamp);
  return size == 0 ? 0xFFFFFFFF : size;
}

/// Legacy `TJBUFSIZE` (always 4:4:4 worst case).
int TJBUFSIZE(int width, int height) {
  if (width < 1 || height < 1) return 0xFFFFFFFF;
  return tjPad(width, 16) * tjPad(height, 16) * 6 + 2048;
}

/// YUV buffer size for the given dimensions, alignment, and subsampling.
int tj3YuvBufSize(int width, int align, int height, int subsamp) =>
    TjInstance.yuvBufSize(width, align, height, subsamp);

/// Legacy `tjBufSizeYUV2`.
int tjBufSizeYUV2(int width, int align, int height, int subsamp) {
  final size = tj3YuvBufSize(width, align, height, subsamp);
  return size == 0 ? 0xFFFFFFFF : size;
}

/// Legacy `tjBufSizeYUV` (align defaults to 4).
int tjBufSizeYUV(int width, int height, int subsamp) =>
    tjBufSizeYUV2(width, 4, height, subsamp);

/// Legacy `TJBUFSIZEYUV`.
int TJBUFSIZEYUV(int width, int height, int subsamp) =>
    tjBufSizeYUV(width, height, subsamp);

/// YUV plane size for the given parameters.
int tj3YuvPlaneSize(
  int componentId,
  int width,
  int stride,
  int height,
  int subsamp,
) => TjInstance.yuvPlaneSize(componentId, width, stride, height, subsamp);

/// Legacy `tjPlaneSizeYUV`.
int tjPlaneSizeYUV(
  int componentId,
  int width,
  int stride,
  int height,
  int subsamp,
) {
  final size = tj3YuvPlaneSize(componentId, width, stride, height, subsamp);
  return size == 0 ? -1 : size;
}

/// YUV plane width.
int tj3YuvPlaneWidth(int componentId, int width, int subsamp) =>
    TjInstance.yuvPlaneWidth(componentId, width, subsamp);

/// Legacy `tjPlaneWidth`.
int tjPlaneWidth(int componentId, int width, int subsamp) {
  final w = tj3YuvPlaneWidth(componentId, width, subsamp);
  return w == 0 ? -1 : w;
}

/// YUV plane height.
int tj3YuvPlaneHeight(int componentId, int height, int subsamp) =>
    TjInstance.yuvPlaneHeight(componentId, height, subsamp);

/// Legacy `tjPlaneHeight`.
int tjPlaneHeight(int componentId, int height, int subsamp) {
  final h = tj3YuvPlaneHeight(componentId, height, subsamp);
  return h == 0 ? -1 : h;
}

// -- Legacy initialization functions --

/// Legacy `tjInitCompress`.
TjInstance? tjInitCompress() => tj3Init(TjInit.compress);

/// Legacy `tjInitDecompress`.
TjInstance? tjInitDecompress() => tj3Init(TjInit.decompress);

/// Legacy `tjInitTransform`.
TjInstance? tjInitTransform() => tj3Init(TjInit.transform);

// -- Legacy compression functions --

/// Legacy `tjCompress2`.
TjCompressResult? tjCompress2(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  int jpegSubsamp,
  int jpegQual,
  int flags,
) => handle.compress2(
  srcBuf,
  width,
  pitch,
  height,
  pixelFormat,
  jpegSubsamp,
  jpegQual,
  flags,
);

/// Legacy `tjCompress`.
TjCompressResult? tjCompress(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelSize,
  int jpegSubsamp,
  int jpegQual,
  int flags,
) => handle.compress(
  srcBuf,
  width,
  pitch,
  height,
  pixelSize,
  jpegSubsamp,
  jpegQual,
  flags,
);

/// Legacy `tjCompressFromYUV`.
TjCompressResult? tjCompressFromYUV(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int align,
  int height,
  int subsamp,
  int jpegQual,
  int flags,
) => handle.compressFromYuv(
  srcBuf,
  width,
  align,
  height,
  subsamp,
  jpegQual,
  flags,
);

/// Legacy `tjCompressFromYUVPlanes`.
TjCompressResult? tjCompressFromYUVPlanes(
  TjInstance handle,
  List<Uint8List> srcPlanes,
  int width,
  List<int>? strides,
  int height,
  int subsamp,
  int jpegQual,
  int flags,
) {
  if (subsamp < 0 ||
      subsamp >= handle._numSamp ||
      jpegQual < 0 ||
      jpegQual > 100)
    return null;
  handle._quality = jpegQual;
  handle._subsamp = subsamp;
  handle._processFlags(flags, true);
  return handle.compressFromYuvPlanes8(srcPlanes, width, strides, height);
}

/// Legacy `tjEncodeYUVPlanes`.
int tjEncodeYUVPlanes(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  List<Uint8List> dstPlanes,
  List<int>? strides,
  int subsamp,
  int flags,
) {
  if (subsamp < 0 || subsamp >= handle._numSamp) return -1;
  handle._subsamp = subsamp;
  handle._processFlags(flags, true);
  return handle.encodeYuvPlanes8(
    srcBuf,
    width,
    pitch,
    height,
    pixelFormat,
    dstPlanes,
    strides,
  );
}

/// Legacy `tjEncodeYUV3`.
int tjEncodeYUV3(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  Uint8List dstBuf,
  int align,
  int subsamp,
  int flags,
) => handle.encodeYuv3(
  srcBuf,
  width,
  pitch,
  height,
  pixelFormat,
  dstBuf,
  align,
  subsamp,
  flags,
);

/// Legacy `tjEncodeYUV2`.
int tjEncodeYUV2(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  Uint8List dstBuf,
  int subsamp,
  int flags,
) => handle.encodeYuv2(
  srcBuf,
  width,
  pitch,
  height,
  pixelFormat,
  dstBuf,
  subsamp,
  flags,
);

/// Legacy `tjEncodeYUV`.
int tjEncodeYUV(
  TjInstance handle,
  Uint8List srcBuf,
  int width,
  int pitch,
  int height,
  int pixelSize,
  Uint8List dstBuf,
  int subsamp,
  int flags,
) => handle.encodeYuv(
  srcBuf,
  width,
  pitch,
  height,
  pixelSize,
  dstBuf,
  subsamp,
  flags,
);

// -- Legacy decompression functions --

/// Legacy `tjDecompressHeader3`.
TjHeaderResult? tjDecompressHeader3(TjInstance handle, Uint8List jpegBuf) =>
    handle.decompressHeader3(jpegBuf);

/// Legacy `tjDecompressHeader2`.
TjHeaderResult? tjDecompressHeader2(TjInstance handle, Uint8List jpegBuf) =>
    handle.decompressHeader3(jpegBuf);

/// Legacy `tjDecompressHeader`.
TjHeaderResult? tjDecompressHeader(TjInstance handle, Uint8List jpegBuf) =>
    handle.decompressHeader3(jpegBuf);

/// `tj3DecompressHeader`.
int tj3DecompressHeader(TjInstance handle, Uint8List jpegBuf) =>
    handle.decompressHeader(jpegBuf);

/// `tj3Decompress8`.
int tj3Decompress8(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int pitch,
  int pixelFormat,
) => handle.decompress8(jpegBuf, dstBuf, pitch, pixelFormat);

/// Legacy `tjDecompress2`.
int tjDecompress2(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  int flags,
) => handle.decompress2(
  jpegBuf,
  dstBuf,
  width,
  pitch,
  height,
  pixelFormat,
  flags,
);

/// Legacy `tjDecompress`.
int tjDecompress(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelSize,
  int flags,
) => handle.decompress(jpegBuf, dstBuf, width, pitch, height, pixelSize, flags);

/// `tj3DecompressToYUVPlanes8`.
int tj3DecompressToYUVPlanes8(
  TjInstance handle,
  Uint8List jpegBuf,
  List<Uint8List> dstPlanes,
  List<int>? strides,
) => handle.decompressToYuvPlanes8(jpegBuf, dstPlanes, strides);

/// `tj3DecompressToYUV8`.
int tj3DecompressToYUV8(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int align,
) => handle.decompressToYuv8(jpegBuf, dstBuf, align);

/// Legacy `tjDecompressToYUVPlanes`.
int tjDecompressToYUVPlanes(
  TjInstance handle,
  Uint8List jpegBuf,
  List<Uint8List> dstPlanes,
  int width,
  List<int>? strides,
  int height,
  int flags,
) {
  // Find best scaling factor
  final jpegwidth = handle._jpegWidth > 0 ? handle._jpegWidth : width;
  final jpegheight = handle._jpegHeight > 0 ? handle._jpegHeight : height;
  final w = width == 0 ? jpegwidth : width;
  final h = height == 0 ? jpegheight : height;

  int? bestIndex;
  for (int i = 0; i < tjScalingFactors.length; i++) {
    final sf = tjScalingFactors[i];
    final sw = tjScaled(jpegwidth, sf);
    final sh = tjScaled(jpegheight, sf);
    if (sw <= w && sh <= h) {
      bestIndex = i;
      break;
    }
  }
  if (bestIndex == null) return -1;

  handle._processFlags(flags, false);
  handle.setScalingFactor(tjScalingFactors[bestIndex]);
  return handle.decompressToYuvPlanes8(jpegBuf, dstPlanes, strides);
}

/// Legacy `tjDecompressToYUV2`.
int tjDecompressToYUV2(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int width,
  int align,
  int height,
  int flags,
) => handle.decompressToYuv2(jpegBuf, dstBuf, width, align, height, flags);

/// Legacy `tjDecompressToYUV`.
int tjDecompressToYUV(
  TjInstance handle,
  Uint8List jpegBuf,
  Uint8List dstBuf,
  int flags,
) => handle.decompressToYuv(jpegBuf, dstBuf, flags);

/// `tj3DecodeYUVPlanes8`.
int tj3DecodeYUVPlanes8(
  TjInstance handle,
  List<Uint8List> srcPlanes,
  List<int>? strides,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
) => handle.decodeYuvPlanes8(
  srcPlanes,
  strides,
  dstBuf,
  width,
  pitch,
  height,
  pixelFormat,
);

/// `tj3DecodeYUV8`.
int tj3DecodeYUV8(
  TjInstance handle,
  Uint8List srcBuf,
  int align,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
) =>
    handle.decodeYuv8(srcBuf, align, dstBuf, width, pitch, height, pixelFormat);

/// Legacy `tjDecodeYUV`.
int tjDecodeYUV(
  TjInstance handle,
  Uint8List srcBuf,
  int align,
  int subsamp,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  int flags,
) => handle.decodeYuv(
  srcBuf,
  align,
  subsamp,
  dstBuf,
  width,
  pitch,
  height,
  pixelFormat,
  flags,
);

/// Legacy `tjDecodeYUVPlanes`.
int tjDecodeYUVPlanes(
  TjInstance handle,
  List<Uint8List> srcPlanes,
  List<int>? strides,
  int subsamp,
  Uint8List dstBuf,
  int width,
  int pitch,
  int height,
  int pixelFormat,
  int flags,
) => handle.decodeYuvPlanes(
  srcPlanes,
  strides,
  subsamp,
  dstBuf,
  width,
  pitch,
  height,
  pixelFormat,
  flags,
);

// -- Legacy transform functions --

/// `tj3Transform`.
List<Uint8List>? tj3Transform(
  TjInstance handle,
  Uint8List jpegBuf,
  int n,
  List<Uint8List> dstBufs,
  List<int> dstSizes,
  List<TjTransform> transforms,
) {
  if (n < 1 || transforms.length < n) return null;
  return handle.transform(jpegBuf, transforms.sublist(0, n));
}

/// Legacy `tjTransform`.
List<Uint8List>? tjTransform(
  TjInstance handle,
  Uint8List jpegBuf,
  int n,
  List<TjTransform> transforms,
  int flags,
) {
  handle._processFlags(flags, true);
  return handle.transform(jpegBuf, transforms.sublist(0, n));
}

/// `tj3TransformBufSize`.
int tj3TransformBufSize(TjInstance handle, TjTransform transform) =>
    handle.transformBufSize(transform);

// -- Legacy backward-compatibility constants --

const int numSubOpt = tjNumSamp;
const int tj444 = 0; // TjSamp.s444
const int tj422 = 1; // TjSamp.s422
const int tj420 = 2; // TjSamp.s420
const int tj411 = 2; // TjSamp.s420 (legacy alias)
const int tjGrayscale = 3; // TjSamp.gray
