/*
 * jpegapicomp.dart
 *
 * Copyright (C) 2010, 2020, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * JPEG compatibility macros/declarations.
 * These declarations are considered internal to the JPEG library; most
 * applications using the library shouldn't need to include this file.
 *
 * In the C version, this file provides macros that map the older API field
 * names (used in JPEG_LIB_VERSION < 70) to the newer ones.  Since this Dart
 * port targets JPEG_LIB_VERSION 80 (see jconfig.dart), we always use the
 * newer field names and provide compatibility accessors for the old names.
 */

import 'jpeglib.dart';
import 'jerror.dart';

// ============================================================
// Compatibility accessors
// ============================================================

// In JPEG_LIB_VERSION >= 70, the following fields are used directly.
// For compatibility with code written for older versions, we provide
// getters/setters that map the underscore-prefixed names to the real ones.
//
// The C macros:
//   _DCT_scaled_size      -> DCT_h_scaled_size
//   _DCT_h_scaled_size    -> DCT_h_scaled_size
//   _DCT_v_scaled_size    -> DCT_v_scaled_size
//   _min_DCT_scaled_size  -> min_DCT_h_scaled_size
//   _min_DCT_h_scaled_size -> min_DCT_h_scaled_size
//   _min_DCT_v_scaled_size -> min_DCT_v_scaled_size
//   _jpeg_width           -> jpeg_width
//   _jpeg_height          -> jpeg_height
//   JERR_ARITH_NOTIMPL    -> JERR_NOT_COMPILED
//
// In the Dart port, the JpegComponentInfo class uses dctHScaledSize /
// dctVScaledSize and the JpegCompress class uses minDctHScaledSize /
// minDctVScaledSize / jpegWidth / jpegHeight.  Since Dart uses camelCase
// naming, these accessors are provided for documentation purposes and
// to serve as a reference for code that may need the old-style names.

/// Extension providing compatibility accessors for JpegComponentInfo.
extension JpegComponentInfoCompat on JpegComponentInfo {
  /// Compatibility alias for [dctHScaledSize] (maps _DCT_h_scaled_size)
  int get dctScaledSize => dctHScaledSize;
  set dctScaledSize(int v) => dctHScaledSize = v;

  /// Compatibility alias for [dctVScaledSize] (maps _DCT_v_scaled_size)
  int get dctVScaledSizeCompat => dctVScaledSize;
}

/// Extension providing compatibility accessors for JpegCompress.
extension JpegCompressCompat on JpegCompress {
  /// Compatibility alias for [minDctHScaledSize] (maps _min_DCT_h_scaled_size)
  int get minDctScaledSize => minDctHScaledSize;
  set minDctScaledSize(int v) => minDctHScaledSize = v;
}

/// Extension providing compatibility accessors for JpegDecompress.
extension JpegDecompressCompat on JpegDecompress {
  /// Compatibility alias for [minDctHScaledSize] (maps _min_DCT_h_scaled_size)
  int get minDctScaledSize => minDctHScaledSize;
  set minDctScaledSize(int v) => minDctHScaledSize = v;

  /// Compatibility alias for [imageWidth] (maps _jpeg_width in old API)
  int get jpegWidthCompat => imageWidth;

  /// Compatibility alias for [imageHeight] (maps _jpeg_height in old API)
  int get jpegHeightCompat => imageHeight;
}

// ============================================================
// Error code compatibility
// ============================================================

/// In JPEG_LIB_VERSION < 70, JERR_ARITH_NOTIMPL was a separate error code.
/// In version >= 70, it maps to JERR_NOT_COMPILED.
/// Since our port targets version 80, we just alias it.
const JMessageCode jerrArithNotImpl = JMessageCode.jerrNotCompiled;
