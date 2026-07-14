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
/// (0.._MAXJSAMPLE).  This is equivalent to the C code's
/// `range_limit[x & RANGE_MASK]` table lookup, where `range_limit` is
/// `sample_range_limit + _CENTERJSAMPLE`.
///
/// The post-IDCT range_limit table layout (indexed by `x & RANGE_MASK`):
///   [0..CENTER-1]                        = CENTER..MAX (identity upper half)
///   [CENTER..2*MAX+1]                    = MAX (clamp high)
///   [2*MAX+2..4*(MAX+1)-CENTER-1]        = 0 (clamp low)
///   [4*(MAX+1)-CENTER..RANGE_MASK]       = 0..CENTER-1 (wrap-around)
int rangeLimit(int x) => currentRangeLimitTbl[x & currentRangeMask];

/// [rangeLimit] with the table and mask hoisted into caller locals, so
/// per-sample lookups read no mutable globals (the kernels hoist
/// `currentRangeLimitTbl`/`currentRangeMask` once at entry).
int rangeLimitP(Uint16List tbl, int mask, int x) => tbl[x & mask];

/// The 8-bit post-IDCT range-limit table (1024 entries, values 0..255),
/// built once (same layout as the C prepare_range_limit_table).  Uint16List
/// so both precisions share one concrete type in kernel locals.
final Uint16List rangeLimitTbl = _buildRangeLimitTbl(maxJsample, centerJsample);

/// The 12-bit post-IDCT range-limit table (16384 entries, values 0..4095,
/// mask 16383, wrapStart = 4*4096-2048).
final Uint16List rangeLimitTbl12 = _buildRangeLimitTbl(
  maxJ12sample,
  centerJ12sample,
);

Uint16List _buildRangeLimitTbl(int maxSample, int centerSample) {
  final int mask = maxSample * 4 + 3;
  final tbl = Uint16List(mask + 1);
  final int wrapStart = 4 * (maxSample + 1) - centerSample; // 896 / 14336
  for (int idx = 0; idx <= mask; idx++) {
    if (idx < centerSample) {
      tbl[idx] = idx + centerSample; // identity upper half
    } else if (idx <= 2 * maxSample + 1) {
      tbl[idx] = maxSample; // clamp high
    } else if (idx < wrapStart) {
      tbl[idx] = 0; // clamp low
    } else {
      tbl[idx] = idx - wrapStart; // wrap-around
    }
  }
  return tbl;
}

// ============================================================
// Per-invocation IDCT precision context
//
// The Dart IDCT kernel signature (coefBlock, quantTable, outputBuf,
// outputCol) omits cinfo/compptr (C has them), so kernels cannot read
// dataPrecision themselves.  Instead, the jddctmgr wrapper closures (which
// capture cinfo) call bindIdctPrecision() before EVERY kernel invocation to
// select the per-precision parameters.  This must happen per-invocation,
// not once at init: two interleaved decompress objects with different
// precisions must not corrupt each other.  Single-isolate safe, consistent
// with the port's module-global workspace pattern.
// ============================================================

/// Post-IDCT range-limit table for the current invocation.
Uint16List currentRangeLimitTbl = rangeLimitTbl;

/// RANGE_MASK for the current invocation (1023 at 8-bit, 16383 at 12-bit).
int currentRangeMask = rangeMask;

/// PASS1_BITS for the current invocation (jidctint.c/jidctred.c/jidctfst.c:
/// 2 at 8-bit, 1 at 12-bit; CONST_BITS is unchanged).
int currentPass1Bits = 2;

/// _MAXJSAMPLE / _CENTERJSAMPLE for the current invocation (used by the
/// float IDCT's center bias and simple-table range limiting).
int currentMaxSample = maxJsample;
int currentCenterSample = centerJsample;

/// Dequantize descale shift for the ifast IDCT (jidctfst.c DEQUANTIZE:
/// IFAST_SCALE_BITS - PASS1_BITS = 0 at 8-bit, 13 - 1 = 12 at 12-bit;
/// unrounded arithmetic shift since USE_ACCURATE_ROUNDING is not defined).
int currentIfastDequantShift = 0;

/// Bind the per-precision IDCT parameters for [dataPrecision] (8 or 12).
/// Called by the jddctmgr dispatch wrappers before each kernel invocation.
///
/// [shadowRecovery] is true when decoding an 8-bit lossy JPEG at
/// dataPrecision 12 (C's SCALING_FACTOR = 16).  The islow/red and float
/// kernels get the x16 premultiplied into their multiplier tables by
/// jddctmgr; the ifast table cannot carry it (quantval*aanscales*16
/// overflows its Int32List for 16-bit DQT entries), so the x16 is folded
/// into the ifast dequant descale instead: (coef*tbl*16) >> 12 ==
/// (coef*tbl) >> 8 exactly (truncating arithmetic shifts, 16 = 1 << 4).
void bindIdctPrecision(int dataPrecision, {bool shadowRecovery = false}) {
  if (dataPrecision == 8) {
    currentRangeLimitTbl = rangeLimitTbl;
    currentRangeMask = rangeMask;
    currentPass1Bits = 2;
    currentMaxSample = maxJsample;
    currentCenterSample = centerJsample;
    currentIfastDequantShift = 0;
  } else {
    currentRangeLimitTbl = rangeLimitTbl12;
    currentRangeMask = rangeMask12;
    currentPass1Bits = 1;
    currentMaxSample = maxJ12sample;
    currentCenterSample = centerJ12sample;
    currentIfastDequantShift = shadowRecovery
        ? 8
        : ifastScaleBits12 - 1; // 12 (8 under shadow)
  }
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
typedef InverseDctMethod =
    void Function(
      List<int> coefBlock,
      List<int> quantTable,
      List<List<int>> outputBuf,
      int outputCol,
    );

/// Inverse DCT method (floating-point): takes coefficient block, quantization
/// table (double), output buffer, and output column offset.
typedef InverseDctFloatMethod =
    void Function(
      List<int> coefBlock,
      List<double> quantTable,
      List<List<int>> outputBuf,
      int outputCol,
    );

/// Range-limit a float IDCT output value and convert to unsigned form
/// (0.._MAXJSAMPLE).  The float IDCT uses `sample_range_limit` directly
/// (without the +_CENTERJSAMPLE offset used by integer IDCTs), because the
/// +_CENTERJSAMPLE offset is already applied to the data before range
/// limiting.  The caller hoists the precision context into locals and
/// passes it in ([maxSample], the range [mask], and [clampLowStart] =
/// 2*(maxSample+1)+centerSample).
///
/// The BASE view of sample_range_limit reachable under `x & RANGE_MASK`
/// (jdmaster.c prepare_range_limit_table; the wrap-around copy lives at
/// base index 4*(MAX+1), above RANGE_MASK, and is only reachable from the
/// post-IDCT +CENTER view):
///   [0..MAX]                          = identity
///   [MAX+1..2*(MAX+1)+CENTER-1]       = MAX (clamp high)
///   [2*(MAX+1)+CENTER..RANGE_MASK]    = 0 (clamp low)
int rangeLimitFloat(int x, int maxSample, int mask, int clampLowStart) {
  final int idx = x & mask;
  if (idx <= maxSample) {
    return idx; // identity
  }
  if (idx < clampLowStart) {
    return maxSample; // clamp high
  }
  return 0; // clamp low
}
