/*
 * jidct_float.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1998, Thomas G. Lane.
 * Modified 2010 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2014, 2022, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a floating-point implementation of the
 * inverse DCT (Discrete Cosine Transform).  In the IJG code, this routine
 * must also perform dequantization of the input coefficients.
 *
 * This implementation should be more accurate than either of the integer
 * IDCT implementations.  However, it may not give the same results on all
 * machines because of differences in roundoff behavior.  Speed will depend
 * on the hardware's floating point capacity.
 *
 * A 2-D IDCT can be done by 1-D IDCT on each column followed by 1-D IDCT
 * on each row (or vice versa, but it's more convenient to emit a row at
 * a time).  Direct algorithms are also available, but they are much more
 * complex and seem not to be any faster when reduced to code.
 *
 * This implementation is based on Arai, Agui, and Nakajima's algorithm for
 * scaled DCT.  Their original paper (Trans. IEICE E-71(11):1095) is in
 * Japanese, but the algorithm is described in the Pennebaker & Mitchell
 * JPEG textbook (see REFERENCES section in file README.ijg).  The following
 * code is based directly on figure 4-8 in P&M.
 * While an 8-point DCT cannot be done in less than 11 multiplies, it is
 * possible to arrange the computation so that many of the multiplies are
 * simple scalings of the final outputs.  These multiplies can then be
 * folded into the multiplications or divisions by the JPEG quantization
 * table entries.  The AA&N method leaves only 5 multiplies and 29 adds
 * to be done in the DCT itself.
 * The primary disadvantage of this method is that with a fixed-point
 * implementation, accuracy is lost due to imprecise representation of the
 * scaled quantization values.  However, that problem does not arise if
 * we use floating point arithmetic.
 */

import 'dart:typed_data';

import 'jdct.dart';

// ============================================================
// Floating-point constants
// ============================================================

const double _c2 = 1.414213562; /* 2*c4 */
const double _c1_847759065 = 1.847759065; /* 2*c2 */
const double _c1_082392200 = 1.082392200; /* 2*(c2-c6) */
const double _c2_613125930 = 2.613125930; /* 2*(c2+c6) */

const double _0_125 = 0.125;

/// Dequantize a coefficient by multiplying it by the multiplier-table entry.
double _dequantize(int coef, double quantval) {
  return coef.toDouble() * quantval;
}

/// Perform dequantization and inverse DCT on one block of coefficients.
///
/// [coefBlock] is the input coefficient block (List<int> of length 64).
/// [quantTable] is the dequantization table (List<double> of length 64).
/// [outputBuf] is the output sample array (List<List<int>>).
/// [outputCol] is the starting column offset in the output array.
void jpegIdctFloat(
  List<int> coefBlock,
  List<double> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  double tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  double tmp10, tmp11, tmp12, tmp13;
  double z5, z10, z11, z12, z13;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Float64List workspace = _workspaceF;

  // Per-precision context (bound by the jddctmgr wrapper via
  // bindIdctPrecision before each invocation), hoisted into locals so the
  // per-sample range limiting reads no mutable globals: center bias
  // (jidctflt.c:218: _CENTERJSAMPLE + 0.5 — 128.5 at 8-bit, 2048.5 at
  // 12-bit), and the simple-table range-limit parameters.
  final int maxS = currentMaxSample;
  final int rmask = currentRangeMask;
  final int clampLow = 2 * (maxS + 1) + currentCenterSample;
  final double centerBias = currentCenterSample.toDouble() + 0.5;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Due to quantization, we will usually find that many of the input
     * coefficients are zero, especially the AC terms.  We can exploit this
     * by short-circuiting the IDCT calculation for any column in which all
     * the AC terms are zero.
     */

    if (coefBlock[ctr + dctSize * 1] == 0 &&
        coefBlock[ctr + dctSize * 2] == 0 &&
        coefBlock[ctr + dctSize * 3] == 0 &&
        coefBlock[ctr + dctSize * 4] == 0 &&
        coefBlock[ctr + dctSize * 5] == 0 &&
        coefBlock[ctr + dctSize * 6] == 0 &&
        coefBlock[ctr + dctSize * 7] == 0) {
      /* AC terms all zero */
      double dcval = _dequantize(
        coefBlock[ctr + dctSize * 0],
        quantTable[ctr + dctSize * 0] * _0_125,
      );

      workspace[ctr + dctSize * 0] = dcval;
      workspace[ctr + dctSize * 1] = dcval;
      workspace[ctr + dctSize * 2] = dcval;
      workspace[ctr + dctSize * 3] = dcval;
      workspace[ctr + dctSize * 4] = dcval;
      workspace[ctr + dctSize * 5] = dcval;
      workspace[ctr + dctSize * 6] = dcval;
      workspace[ctr + dctSize * 7] = dcval;
      continue;
    }

    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0] * _0_125,
    );
    tmp1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2] * _0_125,
    );
    tmp2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4] * _0_125,
    );
    tmp3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6] * _0_125,
    );

    tmp10 = tmp0 + tmp2; /* phase 3 */
    tmp11 = tmp0 - tmp2;

    tmp13 = tmp1 + tmp3; /* phases 5-3 */
    tmp12 = (tmp1 - tmp3) * _c2 - tmp13; /* 2*c4 */

    tmp0 = tmp10 + tmp13; /* phase 2 */
    tmp3 = tmp10 - tmp13;
    tmp1 = tmp11 + tmp12;
    tmp2 = tmp11 - tmp12;

    /* Odd part */

    tmp4 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1] * _0_125,
    );
    tmp5 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3] * _0_125,
    );
    tmp6 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5] * _0_125,
    );
    tmp7 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7] * _0_125,
    );

    z13 = tmp6 + tmp5; /* phase 6 */
    z10 = tmp6 - tmp5;
    z11 = tmp4 + tmp7;
    z12 = tmp4 - tmp7;

    tmp7 = z11 + z13; /* phase 5 */
    tmp11 = (z11 - z13) * _c2; /* 2*c4 */

    z5 = (z10 + z12) * _c1_847759065; /* 2*c2 */
    tmp10 = z5 - z12 * _c1_082392200; /* 2*(c2-c6) */
    tmp12 = z5 - z10 * _c2_613125930; /* 2*(c2+c6) */

    tmp6 = tmp12 - tmp7; /* phase 2 */
    tmp5 = tmp11 - tmp6;
    tmp4 = tmp10 - tmp5;

    workspace[ctr + dctSize * 0] = tmp0 + tmp7;
    workspace[ctr + dctSize * 7] = tmp0 - tmp7;
    workspace[ctr + dctSize * 1] = tmp1 + tmp6;
    workspace[ctr + dctSize * 6] = tmp1 - tmp6;
    workspace[ctr + dctSize * 2] = tmp2 + tmp5;
    workspace[ctr + dctSize * 5] = tmp2 - tmp5;
    workspace[ctr + dctSize * 3] = tmp3 + tmp4;
    workspace[ctr + dctSize * 4] = tmp3 - tmp4;
  }

  /* Pass 2: process rows from work array, store into output array. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    final int wsBase = ctr * dctSize;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Apply signed->unsigned and prepare float->int conversion */
    z5 = workspace[wsBase + 0] + centerBias;
    tmp10 = z5 + workspace[wsBase + 4];
    tmp11 = z5 - workspace[wsBase + 4];

    tmp13 = workspace[wsBase + 2] + workspace[wsBase + 6];
    tmp12 = (workspace[wsBase + 2] - workspace[wsBase + 6]) * _c2 - tmp13;

    tmp0 = tmp10 + tmp13;
    tmp3 = tmp10 - tmp13;
    tmp1 = tmp11 + tmp12;
    tmp2 = tmp11 - tmp12;

    /* Odd part */

    z13 = workspace[wsBase + 5] + workspace[wsBase + 3];
    z10 = workspace[wsBase + 5] - workspace[wsBase + 3];
    z11 = workspace[wsBase + 1] + workspace[wsBase + 7];
    z12 = workspace[wsBase + 1] - workspace[wsBase + 7];

    tmp7 = z11 + z13;
    tmp11 = (z11 - z13) * _c2;

    z5 = (z10 + z12) * _c1_847759065; /* 2*c2 */
    tmp10 = z5 - z12 * _c1_082392200; /* 2*(c2-c6) */
    tmp12 = z5 - z10 * _c2_613125930; /* 2*(c2+c6) */

    tmp6 = tmp12 - tmp7;
    tmp5 = tmp11 - tmp6;
    tmp4 = tmp10 - tmp5;

    /* Final output stage: float->int conversion and range-limit */

    outptr[outputCol + 0] = rangeLimitFloat(
      (tmp0 + tmp7).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 7] = rangeLimitFloat(
      (tmp0 - tmp7).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 1] = rangeLimitFloat(
      (tmp1 + tmp6).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 6] = rangeLimitFloat(
      (tmp1 - tmp6).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 2] = rangeLimitFloat(
      (tmp2 + tmp5).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 5] = rangeLimitFloat(
      (tmp2 - tmp5).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 3] = rangeLimitFloat(
      (tmp3 + tmp4).toInt(),
      maxS,
      rmask,
      clampLow,
    );
    outptr[outputCol + 4] = rangeLimitFloat(
      (tmp3 - tmp4).toInt(),
      maxS,
      rmask,
      clampLow,
    );
  }
}

// Module-level IDCT work array (see note at use site).
final Float64List _workspaceF = Float64List(dctSize2);
