/*
 * jdct.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2022, 2025, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This include file contains common declarations for the forward and
 * inverse DCT modules.  These declarations are private to the DCT managers
 * (jcdctmgr.c, jddctmgr.c) and the individual DCT algorithms.
 * The individual DCT algorithms are kept in separate files to ease
 * machine-dependent tuning (e.g., assembly coding).
 */

import 'dart:typed_data';

import 'jmorecfg.dart';

// ============================================================
// Constants
// ============================================================

/// DCT block size (always 8 in JPEG)
const int dctSize = 8;

/// Total elements in an 8x8 DCT block (DCTSIZE * DCTSIZE)
const int dctSize2 = 64;

// ============================================================
// Fixed-point arithmetic macros (as functions)
//
// All values are expected to be of type int (JLONG).
// Fractional constants are scaled left by CONST_BITS bits.
// CONST_BITS is defined within each module using these macros,
// and may differ from one module to the next.
// ============================================================

/// Convert a positive real constant to an integer scaled by CONST_SCALE.
/// Caution: some C compilers fail to reduce "FIX(constant)" at compile time,
/// thus causing a lot of useless floating-point operations at run time.
int fix(double x, int constBits) {
  return (x * (1 << constBits) + 0.5).toInt();
}

/// Descale and correctly round a value that's scaled by N bits.
/// We assume RIGHT_SHIFT rounds towards minus infinity, so adding
/// the fudge factor is correct for either sign of X.
int descale(int x, int n) {
  return (x + (1 << (n - 1))) >> n;
}

/// Descale without rounding (used by ifast with USE_ACCURATE_ROUNDING undefined).
int descaleNoRound(int x, int n) {
  return x >> n;
}

/// Left shift (used in place of LEFT_SHIFT macro).
int leftShift(int x, int n) => x << n;

/// Right shift (arithmetic, used in place of RIGHT_SHIFT macro).
/// In Dart, >> on int performs arithmetic right shift (sign-extending).
int rightShift(int x, int n) => x >> n;

// ============================================================
// Range limiting
//
// Each IDCT routine is responsible for range-limiting its results and
// converting them to unsigned form (0..MAXJSAMPLE).  The raw outputs could
// be quite far out of range if the input data is corrupt, so a bulletproof
// range-limiting step is required.  We use a mask-and-table-lookup method
// to do the combined operations quickly.
// ============================================================

/// Range-limit a signed IDCT output value and convert to unsigned form
/// (0..MAXJSAMPLE).  This is equivalent to the C code's
/// `range_limit[x & RANGE_MASK]` table lookup, where `range_limit` is
/// `sample_range_limit + CENTERJSAMPLE`.
///
/// The post-IDCT range_limit table layout (1024 entries, indexed by `x & RANGE_MASK`):
///   [0..CENTERJSAMPLE-1]           = CENTERJSAMPLE..MAXJSAMPLE (128..255, identity upper half)
///   [CENTERJSAMPLE..2*MAXJSAMPLE+1] = MAXJSAMPLE (255, clamp high)
///   [2*MAXJSAMPLE+2..4*(MAXJSAMPLE+1)-CENTERJSAMPLE-1] = 0 (clamp low)
///   [4*(MAXJSAMPLE+1)-CENTERJSAMPLE..RANGE_MASK] = 0..CENTERJSAMPLE-1 (wrap-around)
int rangeLimit(int x) => rangeLimitTbl[x & rangeMask];

/// The post-IDCT range-limit table, built once (same layout as the C
/// prepare_range_limit_table).  Exposed so IDCT kernels can hoist it into
/// a local for their inner loops.
final Uint8List rangeLimitTbl = _buildRangeLimitTbl();

Uint8List _buildRangeLimitTbl() {
  final tbl = Uint8List(rangeMask + 1);
  const int wrapStart = 4 * (maxJsample + 1) - centerJsample; // 896
  for (int idx = 0; idx <= rangeMask; idx++) {
    if (idx < centerJsample) {
      tbl[idx] = idx + centerJsample; // identity upper half
    } else if (idx <= 2 * maxJsample + 1) {
      tbl[idx] = maxJsample; // clamp high
    } else if (idx < wrapStart) {
      tbl[idx] = 0; // clamp low
    } else {
      tbl[idx] = idx - wrapStart; // wrap-around
    }
  }
  return tbl;
}

// ============================================================
// Method signatures
// ============================================================

/// Forward DCT method (integer): takes data buffer, modifies in place.
/// The DCT inputs are expected to be signed (range ±CENTERJSAMPLE).
/// The DCT outputs are returned scaled up by a factor of 8.
typedef ForwardDctMethod = void Function(List<int> data);

/// Forward DCT method (floating-point): takes data buffer, modifies in place.
typedef FloatDctMethod = void Function(List<double> data);

/// Inverse DCT method (integer): takes coefficient block, quantization table,
/// output buffer, and output column offset.
/// The routine must dequantize the input data as well as perform the IDCT.
/// The output data is placed into the sample array starting at output_col.
typedef InverseDctMethod = void Function(
    List<int> coefBlock, List<int> quantTable, List<List<int>> outputBuf,
    int outputCol);

/// Inverse DCT method (floating-point): takes coefficient block, quantization
/// table (double), output buffer, and output column offset.
typedef InverseDctFloatMethod = void Function(
    List<int> coefBlock, List<double> quantTable, List<List<int>> outputBuf,
    int outputCol);

/// Range-limit a float IDCT output value and convert to unsigned form
/// (0..MAXJSAMPLE).  The float IDCT uses `sample_range_limit` directly
/// (without the +CENTERJSAMPLE offset used by integer IDCTs), because the
/// +CENTERJSAMPLE offset is already applied to the data before range limiting.
///
/// The sample_range_limit table layout (accessed with `x & RANGE_MASK`):
///   [0..MAXJSAMPLE]               = 0..255 (identity)
///   [MAXJSAMPLE+1..2*MAXJSAMPLE+1] = 255 (clamp high)
///   [2*MAXJSAMPLE+2..4*(MAXJSAMPLE+1)-CENTERJSAMPLE-1] = 0 (clamp low)
///   [4*(MAXJSAMPLE+1)-CENTERJSAMPLE..RANGE_MASK] = 0..CENTERJSAMPLE-1 (wrap)
int rangeLimitFloat(int x) {
  final int idx = x & rangeMask;  // RANGE_MASK = 1023

  if (idx <= maxJsample) {
    // [0..255] = identity
    return idx;
  }
  if (idx <= 2 * maxJsample + 1) {
    // [256..511] = 255 (clamp high)
    return maxJsample;
  }
  final int wrapStart = 4 * (maxJsample + 1) - centerJsample; // 896
  if (idx < wrapStart) {
    // [512..895] = 0 (clamp low)
    return 0;
  }
  // [896..1023] = 0..127 (wrap-around)
  return idx - wrapStart;
}